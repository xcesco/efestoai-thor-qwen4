// ============================================================================
// lab_lm.cu — Famiglia LM Head FP8 N_TILE=128 persistent (T04, issue #33).
//
// Include il TU originale `kernels/dense.cu` e lancia i WRAPPER di produzione
// (lm_head_f32 / lm_head_topk16_f32 / lm_head_argmax_f32 /
// lm_head_sample_top32_batch) con il knob T04 `g_lm_persist_blocks`:
// A/B in-process su 56/60/80 CTA persistent senza ricompilare (il default 56
// riproduce bit-a-bit v0.14.0; il patch passa `blks` come argomento ai kernel
// e ai merge, quindi stride tile / buffer partial / merge restano coerenti).
//
// Geometria di produzione: N = kVocab = 248320 (n_tiles = 1940), K = kHidden
// = 2048, W FP8-E4M3 + row_scale per riga. Epiloghi coperti:
//   EPI 0 = WRITE_LOGITS (lm_head_f32, M >= 12)
//   EPI 1 = FUSED_TOP16  (lm_head_topk16_f32, DFlash2 draft, M = B*7)
//   EPI 2 = FUSED_ARGMAX (lm_head_argmax_f32, greedy target, M in [12,64])
//   EPI 3 = FUSED_TOP32  (lm_head_sample_top32_batch, verify stochastico)
//
// Uso:
//   lab-lm [--cases 1x7,1x56,2x16,2x64,3x32,3x64,0x16] [--blks 56,60,80]
//          [--plan none|full|reduced] [--reps 7] [--warmup 2] [--seed 42]
//          [--ab 56,80] [--csv PATH] [--manifest PATH] [--sha SHA]
//          [--branch NAME] [--no-ref] [--force] [--occupancy]
//          [--tol-ref-abs X --tol-ref-rel Y]
//   --blks 0 (o "--ab 0,80"): knob disattivato -> regola candidata T04
//   del patch (4 x SM count = 80 su Thor 20 SM, fallback 56).
//
// Correctness: reference host fp32 (stessa semantica: logits = sum_k w*x
// per riga, x row_scale; top-k con ordine totale value-desc/index-asc) +
// bit-exactness tra blks (attesa strutturale: l'ordine totale rende il merge
// indipendente dalla partizione tile->CTA) + righe tie 17/5123/7999
// (speculari al self-test engine). Timing: CUDA events, warm-up, repliche,
// mediana/dispersione; --ab alterna l'ordine A/B a replica dispari.
// ============================================================================

#include "lab_util.cuh"
#include "dense.cu" // TU originale (namespace pico) via -I$(SRC)/kernels

#ifdef _OPENMP
#include <omp.h>
#endif

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <string>
#include <vector>

using namespace pico;

namespace {

constexpr int kV = kVocab;   // 248320
constexpr int kK = kHidden;  // 2048
constexpr int kMmax = 64;    // righe X (reference/tamponi dimensionati al max)

// ---------------------------------------------------------------------------
// Args
// ---------------------------------------------------------------------------
struct Case {
    int epi = 1;
    int m = 7;
};

struct Args {
    std::vector<Case> cases = {{1, 7}, {1, 56}, {2, 16}, {2, 64}, {3, 32}, {3, 64}, {0, 16}};
    std::vector<int> blks = {56, 60, 80};
    std::string plan = "full"; // solo EPI 1: none | full | reduced
    int reps = 7;
    int warmup = 2;
    uint32_t seed = 42;
    bool ab = false;
    std::vector<std::string> ab_pair;
    std::string csv_path, manifest_path, sha = "unknown", branch = "unknown";
    bool do_ref = true;
    bool force = false;
    bool occupancy = false;
    double tol_ref_abs = 0.02, tol_ref_rel = 2e-3;
};

void usage() {
    std::printf(
        "lab-lm [--cases 1x7,1x56,2x16,2x64,3x32,3x64,0x16] [--blks 56,60,80] "
        "[--plan none|full|reduced] [--reps 7] [--warmup 2] [--seed 42] "
        "[--ab 56,60] [--csv PATH] [--manifest PATH] [--sha SHA] [--branch "
        "NAME] [--no-ref] [--force] [--occupancy] [--tol-ref-abs X "
        "--tol-ref-rel Y]\n");
}

bool parse_args(int argc, char** argv, Args& a) {
    for (int i = 1; i < argc; ++i) {
        std::string s = argv[i];
        auto need = [&](const char* nm) -> const char* {
            if (i + 1 >= argc) { std::fprintf(stderr, "args: %s richiede valore\n", nm); std::exit(2); }
            return argv[++i];
        };
        auto split_ints = [&](const char* v) {
            std::vector<int> out;
            std::string t = v; size_t p;
            while ((p = t.find(',')) != std::string::npos) { out.push_back(std::atoi(t.substr(0, p).c_str())); t = t.substr(p + 1); }
            if (!t.empty()) out.push_back(std::atoi(t.c_str()));
            return out;
        };
        if (s == "--cases") {
            std::string t = need("--cases"); size_t p;
            a.cases.clear();
            while ((p = t.find(',')) != std::string::npos) {
                std::string c = t.substr(0, p); t = t.substr(p + 1);
                const size_t x = c.find('x');
                if (x == std::string::npos) { std::fprintf(stderr, "case %s: formato ExM\n", c.c_str()); return false; }
                a.cases.push_back({std::atoi(c.substr(0, x).c_str()), std::atoi(c.substr(x + 1).c_str())});
            }
            if (!t.empty()) {
                const size_t x = t.find('x');
                if (x == std::string::npos) { std::fprintf(stderr, "case %s: formato ExM\n", t.c_str()); return false; }
                a.cases.push_back({std::atoi(t.substr(0, x).c_str()), std::atoi(t.substr(x + 1).c_str())});
            }
        }
        else if (s == "--blks") a.blks = split_ints(need("--blks"));
        else if (s == "--plan") a.plan = need("--plan");
        else if (s == "--reps") a.reps = std::atoi(need("--reps"));
        else if (s == "--warmup") a.warmup = std::atoi(need("--warmup"));
        else if (s == "--seed") a.seed = (uint32_t)std::strtoul(need("--seed"), nullptr, 10);
        else if (s == "--ab") {
            a.ab = true;
            std::string t = need("--ab"); size_t p = t.find(',');
            a.ab_pair = {t.substr(0, p), t.substr(p + 1)};
        }
        else if (s == "--csv") a.csv_path = need("--csv");
        else if (s == "--manifest") a.manifest_path = need("--manifest");
        else if (s == "--sha") a.sha = need("--sha");
        else if (s == "--branch") a.branch = need("--branch");
        else if (s == "--no-ref") a.do_ref = false;
        else if (s == "--force") a.force = true;
        else if (s == "--occupancy") a.occupancy = true;
        else if (s == "--tol-ref-abs") a.tol_ref_abs = std::atof(need("--tol-ref-abs"));
        else if (s == "--tol-ref-rel") a.tol_ref_rel = std::atof(need("--tol-ref-rel"));
        else if (s == "-h" || s == "--help") { usage(); std::exit(0); }
        else { std::fprintf(stderr, "lab-lm: argomento sconosciuto %s\n", s.c_str()); usage(); return false; }
    }
    if (a.cases.empty()) { std::fprintf(stderr, "lab-lm: lista cases vuota\n"); return false; }
    for (const Case& c : a.cases) {
        if (c.epi < 0 || c.epi > 3) { std::fprintf(stderr, "case epi=%d fuori range 0..3\n", c.epi); return false; }
        if (c.m < 1 || c.m > kMmax) { std::fprintf(stderr, "case M=%d fuori range 1..%d\n", c.m, kMmax); return false; }
        // gate di coerenza con i wrapper di produzione (path n128 attivo)
        if (c.epi == 0 && c.m < 12) { std::fprintf(stderr, "case 0x%d: EPI0 richiede M>=12\n", c.m); return false; }
        if (c.epi == 2 && (c.m < 12 || c.m > 64)) { std::fprintf(stderr, "case 2x%d: EPI2 richiede M in [12,64]\n", c.m); return false; }
        if (c.epi == 3 && (c.m < 12 || c.m > 64 || c.m % 8 != 0)) { std::fprintf(stderr, "case 3x%d: EPI3 richiede M in [12,64] multiplo di 8\n", c.m); return false; }
    }
    for (int b : a.blks) if (b < 0 || b > 256) { std::fprintf(stderr, "blks %d fuori range 0..256 (0 = regola candidata)\n", b); return false; }
    if (a.plan != "none" && a.plan != "full" && a.plan != "reduced") {
        std::fprintf(stderr, "plan %s: ammissi none|full|reduced\n", a.plan.c_str()); return false;
    }
    return true;
}

// ---------------------------------------------------------------------------
// LUT E4M3 (decode esatta byte->float; le 8 curated values del self-test
// engine sono un sottoinsieme) + plan draft-vocab + reference host.
// ---------------------------------------------------------------------------
struct E4M3Lut {
    float v[256];
    E4M3Lut() {
        for (int b = 0; b < 256; ++b) {
            const float sgn = (b & 0x80) ? -1.0f : 1.0f;
            const int exp = (b >> 3) & 0xF, man = b & 7;
            float x;
            if (exp == 0) x = (man / 8.0f) * 0.015625f;             // subnormale: man * 2^-9
            else if (exp == 0xF && man == 7) x = NAN;               // E4M3FN: NaN
            else x = (1.0f + man / 8.0f) * std::ldexp(1.0f, exp - 7);
            v[b] = sgn * x;
        }
    }
};

// Righe ammissibili per un DraftVocabPlan (tile di 128 righe; kDfVocabTileRows).
std::vector<int> allowed_rows(const DraftVocabPlan* p) {
    std::vector<int> out;
    auto add_tile = [&](int t) {
        for (int r = t * 128; r < std::min((t + 1) * 128, kV); ++r) out.push_back(r);
    };
    if (!p) {
        for (int n = 0; n < kV; ++n) out.push_back(n);
        return out;
    }
    for (int t = 0; t < p->lead0_tiles; ++t) add_tile(t);
    for (int t = p->mid_beg_tile; t < p->mid_beg_tile + p->mid_tiles; ++t) add_tile(t);
    for (int t = p->tail_beg_tile; t < p->tail_beg_tile + p->tail_tiles; ++t) add_tile(t);
    return out;
}

DraftVocabPlan plan_for(const std::string& p) {
    if (p == "full") return {kDfVocabTotalTiles, 0, 0, kDfVocabTotalTiles, 0};
    if (p == "reduced") return {10, 40, 24, kDfVocabTotalTiles, 0}; // 34 tiles < 56 CTA
    return {};
}

// Reference host fp32: logits[r][n] = (sum_k e4m3(W[n,k]) * x_bf16[r,k]) * sc[n]
// (stessa struttura del kernel: MMA fp32 accumulate x row_scale per riga).
void lm_reference(const std::vector<uint8_t>& h_w, const std::vector<float>& h_sc,
                  const std::vector<__nv_bfloat16>& h_x, std::vector<float>& ref_l) {
    ref_l.assign((size_t)kMmax * kV, 0.0f);
    const E4M3Lut lut;
#ifdef _OPENMP
#pragma omp parallel for
#endif
    for (int r = 0; r < kMmax; ++r) {
        const __nv_bfloat16* xr = h_x.data() + (size_t)r * kK;
        for (int n = 0; n < kV; ++n) {
            const uint8_t* wr = h_w.data() + (size_t)n * kK;
            float acc = 0.0f;
            for (int k = 0; k < kK; ++k) acc += lut.v[wr[k]] * __bfloat162float(xr[k]);
            ref_l[(size_t)r * kV + n] = acc * h_sc[n];
        }
    }
}

// Top-K host per una riga: ordine totale value-desc / index-asc (specchia
// pair_better_f32_i32 del merge device), ristretto alle righe del plan.
void host_topk_row(const std::vector<float>& ref_l, int r, const std::vector<int>& allowed,
                   int k_out, std::vector<int32_t>& ids, std::vector<float>& vals) {
    std::vector<int> idx = allowed;
    const float* row = ref_l.data() + (size_t)r * kV;
    std::partial_sort(idx.begin(), idx.begin() + k_out, idx.end(), [&](int a, int b) {
        return (row[a] > row[b]) || (row[a] == row[b] && a < b);
    });
    ids.resize(k_out);
    vals.resize(k_out);
    for (int k = 0; k < k_out; ++k) { ids[k] = idx[k]; vals[k] = row[idx[k]]; }
}

// ---------------------------------------------------------------------------
// Contesto device + fill deterministico (specchia il self-test engine:
// LCG su 8 valori E4M3, righe tie 17/5123/7999 con row_scale boost).
// ---------------------------------------------------------------------------
struct Ctx {
    DenseMat lm{};
    uint8_t* d_w = nullptr;
    float* d_sc = nullptr;
    __nv_bfloat16* d_x = nullptr;   // [kMmax][kK]
    __nv_bfloat16* d_scr = nullptr; // fp8 scratch X_f16 [kMmax][kK]
    float* d_logits = nullptr;      // [kMmax][kV] (EPI0 out / fallback)
    int32_t* d_t16i = nullptr;       // [kMmax][16] EPI1 ids
    float* d_t16v = nullptr;         // [kMmax][16] EPI1 vals
    float* d_tv = nullptr;           // EPI1 tmp [kMmax][128][16] (stride 128 >= 80)
    int32_t* d_ti = nullptr;
    int32_t* d_am = nullptr;         // [kMmax] EPI2 argmax
    void* d_aux = nullptr;           // EPI2 part_v/part_i (>= 64*80*8 B)
    void* d_scr32 = nullptr;         // EPI3 part/topk (>= 64*80*32*8 + 64*256*8)
    int32_t* d_s32 = nullptr;        // EPI3 out_ids [kMmax]
    BatchStepMeta* d_meta = nullptr; // EPI3 (greedy=1 -> top-1 deterministico)
    DraftVocabPlan* d_plan = nullptr;
};

std::string case_str(const Case& c, const std::string& plan) {
    // Nessuna virgola: il writer CSV non quoted i campi.
    return "epi" + std::to_string(c.epi) + "-M" + std::to_string(c.m) + "-" + plan;
}

int k_out_of(int epi) { return epi == 1 ? 16 : (epi == 3 ? 32 : (epi == 2 ? 1 : 0)); }

} // namespace

int main(int argc, char** argv) {
    Args a;
    if (!parse_args(argc, argv, a)) return 2;

    std::printf("== 20-SM Lab :: family=lm (LM Head FP8 N_TILE=128 persistent) ==\n");
    lab::DeviceInfo dev;
    dev.query();
    dev.print();

    // Gate fail-closed memoria unificata
    lab::MemGate g = lab::mem_gate(4096, 2048, 1.0);
    std::printf("mem-gate: %s (MemAvailable=%ld MiB SwapFree=%ld MiB cudaFree=%.2f GiB)\n",
                g.ok ? "OK" : "FAIL", g.mem_available_mb, g.swap_free_mb, g.cuda_free_gib);
    if (!g.ok && !a.force) {
        std::printf("gate: %s — run rinviato (usa --force per ignorare)\n", g.reason.c_str());
        return 3;
    }

    // Burn per ramp-up clock (misure fredde = sistematicamente lente)
    std::printf("gpu-warmup: 400 ms burn a banda...\n");
    lab::gpu_warmup(400);

    // ---- buffer device ----------------------------------------------------
    Ctx x;
    const size_t w_n = (size_t)kV * kK;
    std::printf("budget: W=%.1f MiB sc=%.2f MiB logits=%.1f MiB (V=%d K=%d)\n",
                w_n / 1048576.0, (size_t)kV * 4 / 1048576.0,
                (size_t)kMmax * kV * 4 / 1048576.0, kV, kK);
    LAB_CHECK(cudaMalloc(&x.d_w, w_n));
    LAB_CHECK(cudaMalloc(&x.d_sc, (size_t)kV * 4));
    LAB_CHECK(cudaMalloc(&x.d_x, (size_t)kMmax * kK * 2));
    LAB_CHECK(cudaMalloc(&x.d_scr, (size_t)kMmax * kK * 2));
    LAB_CHECK(cudaMalloc(&x.d_logits, (size_t)kMmax * kV * 4));
    LAB_CHECK(cudaMalloc(&x.d_t16i, (size_t)kMmax * 16 * 4));
    LAB_CHECK(cudaMalloc(&x.d_t16v, (size_t)kMmax * 16 * 4));
    LAB_CHECK(cudaMalloc(&x.d_tv, (size_t)kMmax * 128 * 16 * 4));
    LAB_CHECK(cudaMalloc(&x.d_ti, (size_t)kMmax * 128 * 16 * 4));
    LAB_CHECK(cudaMalloc(&x.d_am, (size_t)kMmax * 4));
    LAB_CHECK(cudaMalloc(&x.d_aux, (size_t)1 << 20));
    LAB_CHECK(cudaMalloc(&x.d_scr32, (size_t)4 << 20));
    LAB_CHECK(cudaMalloc(&x.d_s32, (size_t)kMmax * 4));
    LAB_CHECK(cudaMalloc(&x.d_meta, sizeof(BatchStepMeta)));
    LAB_CHECK(cudaMalloc(&x.d_plan, 256));
    x.lm.dtype = DenseDType::FP8;
    x.lm.N = kV;
    x.lm.K = kK;
    x.lm.fp8 = x.d_w;
    x.lm.row_scale = x.d_sc;

    // ---- fill host deterministico (LCG engine-style) ----------------------
    std::vector<uint8_t> h_w(w_n);
    std::vector<float> h_sc(kV);
    std::vector<__nv_bfloat16> h_x((size_t)kMmax * kK);
    {
        uint64_t rng = 0x13579BDF2468ACE0ull;
        const uint8_t fp8_vals[8] = {0x38, 0x3C, 0xB8, 0x40, 0x34, 0xBC, 0x30, 0xB4};
        for (auto& v : h_w) v = fp8_vals[(rng = rng * 6364136223846793005ull + 1) >> 61];
        // Righe tie esatte (17 == 5123 == 7999) + boost scale: verificano il
        // tie-breaking value-desc/index-asc in tutti gli epiloghi.
        for (int k = 0; k < kK; ++k) {
            h_w[(size_t)5123 * kK + k] = h_w[(size_t)17 * kK + k];
            h_w[(size_t)7999 * kK + k] = h_w[(size_t)17 * kK + k];
        }
        for (int r = 0; r < kV; ++r) h_sc[r] = 0.02f + 0.005f * (float)(r % 7);
        h_sc[17] = h_sc[5123] = h_sc[7999] = 0.15f;
        for (auto& xv : h_x)
            xv = __float2bfloat16((float)((int)(((rng = rng * 6364136223846793005ull + 1) >> 60) % 9) - 4) * 0.25f);
    }
    LAB_CHECK(cudaMemcpy(x.d_w, h_w.data(), w_n, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(x.d_sc, h_sc.data(), (size_t)kV * 4, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(x.d_x, h_x.data(), (size_t)kMmax * kK * 2, cudaMemcpyHostToDevice));
    (void)a.seed; // fill deterministico LCG (indipendente da --seed: speculare al self-test engine)

    // BatchStepMeta per EPI3: greedy=1 -> out_ids = top-1 deterministico.
    {
        std::vector<BatchStepMeta> hm(1);
        std::memset(&hm[0], 0, sizeof(BatchStepMeta));
        hm[0].max_top_k = 32;
        for (int b = 0; b < kMaxSlots; ++b) {
            hm[0].greedy[b] = 1;
            hm[0].temperature[b] = 1.0f;
            hm[0].top_p[b] = 1.0f;
            hm[0].top_k[b] = 32;
        }
        LAB_CHECK(cudaMemcpy(x.d_meta, hm.data(), sizeof(BatchStepMeta), cudaMemcpyHostToDevice));
    }

    // DraftVocabPlan device (EPI1)
    DraftVocabPlan* plan_dev = nullptr;
    if (a.plan != "none") {
        const DraftVocabPlan hp = plan_for(a.plan);
        LAB_CHECK(cudaMemcpy(x.d_plan, &hp, sizeof(DraftVocabPlan), cudaMemcpyHostToDevice));
        plan_dev = x.d_plan;
    }

    cudaStream_t stream = 0;

    // ---- reference host (una volta; slice per M) --------------------------
    std::vector<float> ref_l;
    std::vector<int> allowed;      // righe del plan (solo EPI1 consuma il plan)
    std::vector<int> allowed_full; // tutte le colonne (EPI0/2/3)
    DraftVocabPlan hp{};
    if (a.do_ref) {
        std::printf("reference host fp32 (%d righe x %d cols, OpenMP=%s)...\n", kMmax, kV,
#ifdef _OPENMP
                    "si"
#else
                    "no"
#endif
        );
        lm_reference(h_w, h_sc, h_x, ref_l);
        if (a.plan != "none") hp = plan_for(a.plan);
        allowed = allowed_rows(a.plan != "none" ? &hp : nullptr);
        allowed_full.resize(kV);
        for (int n = 0; n < kV; ++n) allowed_full[n] = n;
        std::printf("reference calcolata (plan=%s: %zu righe ammissibili per EPI1)\n",
                    a.plan.c_str(), allowed.size());
    }

    // ---- occupancy --------------------------------------------------------
    if (a.occupancy) {
        lab::print_occupancy("mma_n128<1,0>", k_fp8_lmhead_mma_n128<1, 0>, 256, 0);
        lab::print_occupancy("mma_n128<2,0>", k_fp8_lmhead_mma_n128<2, 0>, 256, 0);
        lab::print_occupancy("mma_n128<8,0>", k_fp8_lmhead_mma_n128<8, 0>, 256, 0);
        lab::print_occupancy("mma_n128<1,1>", k_fp8_lmhead_mma_n128<1, 1>, 256, 0);
        lab::print_occupancy("mma_n128<8,3>", k_fp8_lmhead_mma_n128<8, 3>, 256, 0);
        lab::print_occupancy("argmax_merge_56", k_argmax_merge_56, 64, 0);
        lab::print_occupancy("topk_stage2<16,16>", k_topk_stage2_56<16, 16>, 64, 0);
        lab::print_occupancy("topk_stage2<32,256>", k_topk_stage2_56<32, 256>, 64, 0);
    }

    // ---- launch per case --------------------------------------------------
    // blks=0: knob disattivato -> vale la regola candidata del patch T04
    // (4 x SM count, con fallback 56); il mirror host sotto reproduce la
    // stessa risoluzione per offset/tag/CSV.
    auto eff_blks = [&](int v) {
        return v > 0 ? v : (dev.sms > 0 ? 4 * dev.sms : kLmPersistBlocks);
    };
    auto run_case = [&](const Case& c, int blks_val, cudaStream_t st) {
        g_lm_persist_blocks = blks_val; // knob T04 in-process (global > env > 4xSM > 56)
        const int M = c.m;
        switch (c.epi) {
            case 0:
                lm_head_f32(nullptr, x.lm, x.d_x, x.d_logits, M, x.d_scr, st);
                break;
            case 1:
                lm_head_topk16_f32(nullptr, x.lm, x.d_x, x.d_t16i, x.d_t16v, x.d_tv, x.d_ti,
                                   x.d_logits, M, x.d_scr, st, plan_dev);
                break;
            case 2:
                lm_head_argmax_f32(nullptr, x.lm, x.d_x, x.d_am, M, x.d_scr, x.d_aux,
                                   x.d_logits, st);
                break;
            case 3:
                // sample_mode=2 (k_sample_tree_rows_batch): out_ids[row] per
                // tutte le M righe — stesso invariante del self-test engine
                // (greedy=1 -> out_ids[row] == top-1 == argmax della riga).
                lm_head_sample_top32_batch(nullptr, x.lm, x.d_x, nullptr, x.d_meta, x.d_s32,
                                           nullptr, x.d_scr32, x.d_logits, M / 8, 8, 2,
                                           x.d_scr, st);
                break;
        }
    };

    // ---- fetch output per case (buffer host dimensionati al case) ---------
    struct Fetch {
        std::vector<float> logits; // EPI0: [M][kV]
        std::vector<int32_t> ids;   // EPI1/2/3: out ids
        std::vector<float> vals;    // EPI1/3: out vals
        std::vector<int32_t> ids32; // EPI3: top-32 gathered (stride 256)
        std::vector<float> vals32;
    };
    auto fetch_case = [&](const Case& c, int blks_val, Fetch& f) {
        const int M = c.m;
        const int bv = eff_blks(blks_val); // offset EPI3 coerenti con la grid effettiva
        f.logits.clear(); f.ids.clear(); f.vals.clear(); f.ids32.clear(); f.vals32.clear();
        switch (c.epi) {
            case 0: {
                f.logits.resize((size_t)M * kV);
                LAB_CHECK(cudaMemcpy(f.logits.data(), x.d_logits, (size_t)M * kV * 4, cudaMemcpyDeviceToHost));
                break;
            }
            case 1: {
                f.ids.resize((size_t)M * 16);
                f.vals.resize((size_t)M * 16);
                LAB_CHECK(cudaMemcpy(f.ids.data(), x.d_t16i, (size_t)M * 16 * 4, cudaMemcpyDeviceToHost));
                LAB_CHECK(cudaMemcpy(f.vals.data(), x.d_t16v, (size_t)M * 16 * 4, cudaMemcpyDeviceToHost));
                break;
            }
            case 2: {
                f.ids.resize(M);
                LAB_CHECK(cudaMemcpy(f.ids.data(), x.d_am, (size_t)M * 4, cudaMemcpyDeviceToHost));
                break;
            }
            case 3: {
                f.ids.resize(M);
                LAB_CHECK(cudaMemcpy(f.ids.data(), x.d_s32, (size_t)M * 4, cudaMemcpyDeviceToHost));
                // top-32 region dentro d_scr32: replica degli offset del wrapper
                auto align256_sz = [](size_t v) { return (v + 255ull) & ~255ull; };
                size_t off = 0;
                off += align256_sz((size_t)M * bv * 32 * 4); // part_v
                off += align256_sz((size_t)M * bv * 32 * 4); // part_i
                const size_t o_ti = off;
                off += align256_sz((size_t)M * kMaxSampleTopK * 4);
                f.ids32.resize((size_t)M * 32);
                f.vals32.resize((size_t)M * 32);
                std::vector<int32_t> tmpi((size_t)M * kMaxSampleTopK);
                std::vector<float> tmpv((size_t)M * kMaxSampleTopK);
                LAB_CHECK(cudaMemcpy(tmpi.data(), (char*)x.d_scr32 + o_ti, (size_t)M * kMaxSampleTopK * 4, cudaMemcpyDeviceToHost));
                LAB_CHECK(cudaMemcpy(tmpv.data(), (char*)x.d_scr32 + off, (size_t)M * kMaxSampleTopK * 4, cudaMemcpyDeviceToHost));
                for (int r = 0; r < M; ++r)
                    for (int k = 0; k < 32; ++k) {
                        f.ids32[(size_t)r * 32 + k] = tmpi[(size_t)r * kMaxSampleTopK + k];
                        f.vals32[(size_t)r * 32 + k] = tmpv[(size_t)r * kMaxSampleTopK + k];
                    }
                break;
            }
        }
    };

    // ---- confronto vs reference host --------------------------------------
    auto cmp_ref = [&](const Case& c, const Fetch& f, lab::CmpResult& cid) {
        const int M = c.m;
        const int ko = k_out_of(c.epi);
        cid = lab::CmpResult{};
        if (c.epi == 0) {
            // logits: le prime M righe di ref_l sono contigue [M][kV] come f.logits
            cid = lab::compare_f32(ref_l.data(), f.logits.data(), (size_t)M * kV,
                                   a.tol_ref_abs, a.tol_ref_rel);
            return;
        }
        std::vector<int32_t> rids;
        std::vector<float> rvals;
        size_t nd = 0;
        double ma = 0, mr = 0;
        const std::vector<int>& rows = (c.epi == 1) ? allowed : allowed_full;
        for (int r = 0; r < M; ++r) {
            host_topk_row(ref_l, r, rows, ko, rids, rvals);
            const int32_t* gi = (c.epi == 1) ? f.ids.data() + (size_t)r * 16
                               : (c.epi == 3) ? f.ids32.data() + (size_t)r * 32
                               : f.ids.data() + r; // epi == 2
            const float* gv = (c.epi == 1) ? f.vals.data() + (size_t)r * 16
                             : (c.epi == 3) ? f.vals32.data() + (size_t)r * 32
                             : nullptr;          // epi == 2: solo ids
            for (int k = 0; k < ko; ++k) {
                if (gi[k] != rids[k]) ++nd;
                if (gv) {
                    const double ad = std::fabs((double)gv[k] - (double)rvals[k]);
                    const double rel = ad / (std::fabs((double)rvals[k]) + 1e-12);
                    ma = std::max(ma, ad);
                    mr = std::max(mr, rel);
                    if (ad > a.tol_ref_abs && rel > a.tol_ref_rel) ++nd;
                }
            }
            // mode 2: out_ids[row] == top-1 della riga == ids32[row*32]
            // (invariante del self-test engine: greedy -> == argmax).
            if (c.epi == 3 && f.ids[r] != f.ids32[(size_t)r * 32]) ++nd;
        }
        cid.n = (size_t)M * ko;
        cid.n_diff = nd;
        cid.max_abs = ma;
        cid.max_rel = mr;
        cid.pass = (nd == 0);
    };

    // ---- bit-exactness tra blks -------------------------------------------
    auto cmp_bit = [&](const Case& c, const Fetch& fa, const Fetch& fb, lab::CmpResult& cr) {
        cr = lab::CmpResult{};
        if (!fa.logits.empty()) {
            cr = lab::compare_f32(fa.logits.data(), fb.logits.data(), fa.logits.size(), 0.0, 0.0);
            return;
        }
        const size_t n_ids = fa.ids.size();
        const size_t n_v = fa.vals.size();
        const size_t n_32 = fa.ids32.size();
        cr.n = n_ids + n_v + n_32 * 2;
        size_t nd = 0;
        double ma = 0, mr = 0;
        for (size_t i = 0; i < n_ids; ++i)
            if (fa.ids[i] != fb.ids[i]) { ++nd; ma = std::max(ma, 1.0); }
        for (size_t i = 0; i < n_v; ++i) {
            const double ad = std::fabs((double)fa.vals[i] - (double)fb.vals[i]);
            ma = std::max(ma, ad);
            mr = std::max(mr, ad / (std::fabs((double)fb.vals[i]) + 1e-12));
            if (ad > 0.0) ++nd;
        }
        for (size_t i = 0; i < n_32; ++i) {
            if (fa.ids32[i] != fb.ids32[i]) { ++nd; ma = std::max(ma, 1.0); }
            const double ad = std::fabs((double)fa.vals32[i] - (double)fb.vals32[i]);
            ma = std::max(ma, ad);
            mr = std::max(mr, ad / (std::fabs((double)fb.vals32[i]) + 1e-12));
            if (ad > 0.0) ++nd;
        }
        cr.n_diff = nd;
        cr.max_abs = ma;
        cr.max_rel = mr;
        cr.pass = (nd == 0);
    };

    // ---- CSV ---------------------------------------------------------------
    lab::Csv csv;
    if (!a.csv_path.empty()) {
        csv.open(a.csv_path);
        csv.header_row({"family", "config", "variant", "kind", "rep", "ms",
                        "median_ms", "mean_ms", "sd_ms", "cv", "min_ms", "max_ms",
                        "reps_valid", "reps_total", "contaminated"});
    }
    auto csv_stats = [&](const std::string& cfg, const std::string& variant,
                         const lab::BenchStats& st) {
        if (!csv.opened) return;
        for (int i = 0; i < (int)st.samples_ms.size(); ++i)
            csv.row({"lm", cfg, variant, "rep", std::to_string(i),
                     std::to_string(st.samples_ms[i]), "", "", "", "", "", "", "", "", ""});
        csv.row({"lm", cfg, variant, "stats", "", "",
                 std::to_string(st.median), std::to_string(st.mean),
                 std::to_string(st.stddev), std::to_string(st.cv),
                 std::to_string(st.min_ms), std::to_string(st.max_ms),
                 std::to_string(st.reps_valid), std::to_string(st.reps_total),
                 st.contaminated ? "1" : "0"});
    };
    auto csv_cmp = [&](const std::string& cfg, const std::string& variant,
                       const lab::CmpResult& c) {
        if (!csv.opened) return;
        csv.row({"lm", cfg, variant, "cmp", "stats", "", "", "", "", "",
                 std::to_string(c.max_abs), std::to_string(c.max_rel),
                 std::to_string(c.n_diff), "", c.pass ? "0" : "1"});
    };

    bool all_pass = true;

    // ---- A/B mode: per ogni case, blks A vs B alternati --------------------
    if (a.ab) {
        if (a.ab_pair.size() != 2) { std::fprintf(stderr, "--ab richiede B1,B2\n"); return 2; }
        const int Sa = std::atoi(a.ab_pair[0].c_str()), Sb = std::atoi(a.ab_pair[1].c_str());
        const int eA = eff_blks(Sa), eB = eff_blks(Sb);
        std::printf("\n-- A/B alternato: A=blks%d vs B=blks%d (reps=%d, warmup=%d) --\n",
                    eA, eB, a.reps, a.warmup);
        for (const Case& c : a.cases) {
            const std::string cfg = case_str(c, a.plan);
            auto fa = [&](cudaStream_t st) { run_case(c, Sa, st); };
            auto fb = [&](cudaStream_t st) { run_case(c, Sb, st); };
            lab::ABStats ab = lab::ab_bench((cfg + " blks" + std::to_string(eA)).c_str(), fa,
                                            (cfg + " blks" + std::to_string(eB)).c_str(), fb,
                                            a.warmup, a.reps, stream);
            csv_stats(cfg, "A", ab.a);
            csv_stats(cfg, "B", ab.b);
            // equivalenza bit-a-bit tra blks
            run_case(c, Sa, stream);
            LAB_CHECK(cudaStreamSynchronize(stream));
            Fetch fA;
            fetch_case(c, Sa, fA);
            run_case(c, Sb, stream);
            LAB_CHECK(cudaStreamSynchronize(stream));
            Fetch fB;
            fetch_case(c, Sb, fB);
            lab::CmpResult cb;
            cmp_bit(c, fA, fB, cb);
            lab::print_cmp((cfg + " bit-exact").c_str(), cb, 0.0, 0.0);
            csv_cmp(cfg, "bit-exact", cb);
            if (!cb.pass) all_pass = false;
        }
        if (!a.manifest_path.empty())
            lab::write_manifest(a.manifest_path, "lm-ab", a.sha, a.branch,
                                {{"sa", std::to_string(Sa)}, {"sb", std::to_string(Sb)},
                                 {"plan", a.plan}, {"V", std::to_string(kV)}, {"K", std::to_string(kK)},
                                 {"reps", std::to_string(a.reps)}, {"warmup", std::to_string(a.warmup)}});
        return all_pass ? 0 : 1;
    }

    // ---- Mode standard: per case, sweep blks (correctness + bench) --------
    for (const Case& c : a.cases) {
        const std::string cfg = case_str(c, a.plan);
        Fetch base;
        bool have_base = false;
        for (size_t vi = 0; vi < a.blks.size(); ++vi) {
            const int blks_val = a.blks[vi];
            const int eff = eff_blks(blks_val);
            std::printf("\n-- case %s blks=%d (eff=%d) --\n", cfg.c_str(), blks_val, eff);
            run_case(c, blks_val, stream);
            LAB_CHECK(cudaStreamSynchronize(stream));
            Fetch f;
            fetch_case(c, blks_val, f);
            if (a.do_ref) {
                lab::CmpResult cid;
                cmp_ref(c, f, cid);
                lab::print_cmp((cfg + " vs ref").c_str(), cid, a.tol_ref_abs, a.tol_ref_rel);
                csv_cmp(cfg, "ref-cmp", cid);
                if (!cid.pass) all_pass = false;
            }
            if (vi == 0) {
                base = f;
                have_base = true;
            } else if (have_base) {
                lab::CmpResult cb;
                cmp_bit(c, base, f, cb);
                lab::print_cmp((cfg + " bit-exact vs blks" + std::to_string(eff_blks(a.blks[0]))).c_str(),
                               cb, 0.0, 0.0);
                csv_cmp(cfg, "bit-cmp", cb);
                if (!cb.pass) all_pass = false;
            }
            auto fn = [&](cudaStream_t st) { run_case(c, blks_val, st); };
            lab::BenchStats st = lab::bench(fn, a.warmup, a.reps, stream);
            lab::print_stats((cfg + " blks" + std::to_string(eff)).c_str(), st);
            csv_stats(cfg, "blks" + std::to_string(eff), st);
        }
    }

    if (!a.manifest_path.empty()) {
        std::string cs;
        for (const Case& c : a.cases) cs += std::to_string(c.epi) + "x" + std::to_string(c.m) + ",";
        std::string bs;
        for (int b : a.blks) bs += std::to_string(b) + ",";
        lab::write_manifest(a.manifest_path, "lm", a.sha, a.branch,
                            {{"cases", cs}, {"blks", bs}, {"plan", a.plan},
                             {"V", std::to_string(kV)}, {"K", std::to_string(kK)},
                             {"Mmax", std::to_string(kMmax)}, {"seed", std::to_string(a.seed)},
                             {"reps", std::to_string(a.reps)}, {"warmup", std::to_string(a.warmup)},
                             {"tol_ref", std::to_string(a.tol_ref_abs) + "/" + std::to_string(a.tol_ref_rel)}});
    }

    LAB_CHECK(cudaFree(x.d_w)); LAB_CHECK(cudaFree(x.d_sc));
    LAB_CHECK(cudaFree(x.d_x)); LAB_CHECK(cudaFree(x.d_scr));
    LAB_CHECK(cudaFree(x.d_logits)); LAB_CHECK(cudaFree(x.d_t16i)); LAB_CHECK(cudaFree(x.d_t16v));
    LAB_CHECK(cudaFree(x.d_tv)); LAB_CHECK(cudaFree(x.d_ti)); LAB_CHECK(cudaFree(x.d_am));
    LAB_CHECK(cudaFree(x.d_aux)); LAB_CHECK(cudaFree(x.d_scr32)); LAB_CHECK(cudaFree(x.d_s32));
    LAB_CHECK(cudaFree(x.d_meta)); LAB_CHECK(cudaFree(x.d_plan));
    std::printf("\nesito: %s\n", all_pass ? "PASS" : "FAIL");
    return all_pass ? 0 : 1;
}