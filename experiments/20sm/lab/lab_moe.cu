// ============================================================================
// lab_moe.cu — banco MoE NVFP4 persistente (Epic #30, T03 / issue #34).
//
// Misura i kernel persistenti di decode/verify con launch DIRECT dai template
// (i knob upstream PICO_MOE_PCTAS_* sono statiche function-local: una griglia
// per processo; qui la grid e' un parametro del banco):
//   - k_moe_nvfp4_gate_up_nosmem_v8_persist<1, MT, CS, FUSE_X>  <<<P, 32>>>
//   - k_moe_nvfp4_down_nosmem_v8_persist<1, MT, CS>             <<<P, 32>>>
// default v0.14.0: P=336 (24x14) per entrambi, FUSE_X=true, queue dinamica.
// Candidati su 20 SM: 280 (14x20), 400 (20x20), 480 (24x20).
//
// Routing sintetico deterministico host (top-8 su 256 esperti, T token):
// esp_cnt/exp_off/active_exp/num_active/sorted_tok/sorted_w come le produce
// la routing upstream. GU e DN sono misurati separatamente (sweep A/B vs
// baseline 336) e in coppia (pair vs somma: overlap/DN-early-start).
//
// --prefill: stage mode 9 (tcgen05 small experts + cuBLASLt grouped large).
// Usa i global del patch isolato (g_moe_m9_tc_ctas / g_moe_m9_tc_timing_ov)
// per A/B in-process delle CTA tc05 {12,14,16,18,20} in overlap (t=0) e
// seriale (t=2), con cattura n_small/n_large e pass subprof a T=2048.
//
// Include il TU moe_nvfp4.cu + dense.o + hc4.o (dipendenze cross-TU).
// ============================================================================

#include "lab_util.cuh"
#include "moe_nvfp4.cu"

#include <algorithm>
#include <cstdlib>
#include <map>
#include <numeric>
#include <string>
#include <vector>

using namespace pico;
using namespace lab;

namespace {

struct Args {
    std::vector<int> ts = {1, 8, 16};                  // token per launch (decode/verify)
    std::vector<int> pctas = {336, 280, 400, 480};     // griglie candidate (baseline = 336 default)
    bool do_gu = true, do_dn = true, do_pair = true;
    bool prefill = false;                              // stage prefill mode 9 (invece decode)
    std::vector<int> pts = {256, 1024, 2048};          // token per launch (prefill)
    std::vector<int> pfctas = {12, 14, 16, 18, 20};    // CTA tc05 small-expert candidate
    int reps = 7;
    int warmup = 2;
    uint32_t seed = 42;
    bool occupancy = false;
    bool force = false;
    double tol_abs = 0.02, tol_rel = 0.02;
    std::string csv_path, manifest_path, sha, branch;
};

void split_ints(const std::string& s, std::vector<int>& out) {
    out.clear();
    size_t p = 0;
    while (p < s.size()) {
        size_t q = s.find(',', p);
        if (q == std::string::npos) q = s.size();
        out.push_back(std::atoi(s.substr(p, q - p).c_str()));
        p = q + 1;
    }
}

void usage() {
    std::printf(
        "uso: lab-moe [--t 1,8,16] [--pctas 336,280,400,480] [--gu-only] "
        "[--dn-only] [--pair-only] [--reps N] [--warmup N] [--seed S] "
        "[--occupancy] [--force] [--csv P] [--manifest P] [--sha S] [--branch B]\n"
        "  baseline griglia = 336 (default v0.14.0); ogni altro valore e' "
        "candidato A/B.\n"
        "prefill mode 9: --prefill [--pt 256,1024,2048] [--pfctas 12,14,16,18,20]\n"
        "  baseline = auto (12 CTA overlap / 14 CTA seriale); ogni altro valore\n"
        "  di CTA e' candidato A/B, overlap (t=0) e seriale (t=2) separati.\n");
}

bool parse_args(int argc, char** argv, Args& a) {
    for (int i = 1; i < argc; ++i) {
        std::string k = argv[i];
        auto nx = [&](const char* n) -> const char* {
            if (i + 1 >= argc) { std::printf("%s: manca valore\n", n); std::exit(2); }
            return argv[++i];
        };
        if (k == "--t") split_ints(nx("--t"), a.ts);
        else if (k == "--pctas") split_ints(nx("--pctas"), a.pctas);
        else if (k == "--gu-only") { a.do_dn = a.do_pair = false; }
        else if (k == "--dn-only") { a.do_gu = a.do_pair = false; }
        else if (k == "--pair-only") { a.do_gu = a.do_dn = false; }
        else if (k == "--prefill") a.prefill = true;
        else if (k == "--pt") split_ints(nx("--pt"), a.pts);
        else if (k == "--pfctas") split_ints(nx("--pfctas"), a.pfctas);
        else if (k == "--reps") a.reps = std::atoi(nx("--reps"));
        else if (k == "--warmup") a.warmup = std::atoi(nx("--warmup"));
        else if (k == "--seed") a.seed = (uint32_t)std::strtoul(nx("--seed"), nullptr, 10);
        else if (k == "--occupancy") a.occupancy = true;
        else if (k == "--force") a.force = true;
        else if (k == "--tol-abs") a.tol_abs = std::atof(nx("--tol-abs"));
        else if (k == "--tol-rel") a.tol_rel = std::atof(nx("--tol-rel"));
        else if (k == "--csv") a.csv_path = nx("--csv");
        else if (k == "--manifest") a.manifest_path = nx("--manifest");
        else if (k == "--sha") a.sha = nx("--sha");
        else if (k == "--branch") a.branch = nx("--branch");
        else if (k == "-h" || k == "--help") { usage(); std::exit(0); }
        else { std::printf("opzione sconosciuta: %s\n", k.c_str()); usage(); return false; }
    }
    return true;
}

// Routing sintetico deterministico: top-kTop su kExperts per T token.
struct Routing {
    std::vector<int32_t> exp_cnt, exp_off, active_exp, sorted_tok;
    std::vector<float> sorted_w;
    int num_active = 0;
};

Routing make_routing(int T, uint32_t seed) {
    const int max_pairs = T * kTopK;
    std::mt19937 g(seed + 101);
    std::uniform_real_distribution<float> ud(0.0f, 1.0f);
    Routing r;
    r.exp_cnt.assign(kExperts, 0);
    r.exp_off.assign(kExperts + 1, 0);
    r.active_exp.assign(kExperts, 0);
    r.sorted_tok.assign(max_pairs, 0);
    r.sorted_w.assign(max_pairs, 0.0f);
    std::vector<int> idx(kExperts);
    std::iota(idx.begin(), idx.end(), 0);
    std::vector<float> score(kExperts);
    for (int t = 0; t < T; ++t) {
        for (int e = 0; e < kExperts; ++e) score[e] = ud(g);
        std::partial_sort(idx.begin(), idx.begin() + kTopK, idx.end(),
                          [&](int x, int y) { return score[x] > score[y]; });
        for (int k = 0; k < kTopK; ++k) {
            const int e = idx[k];
            r.sorted_tok[r.exp_off[e + 1] + r.exp_cnt[e]] = 0; // placeholder
            r.exp_cnt[e]++;
        }
    }
    // espandi: secondo passaggio ordinato per esperto (stabile)
    std::vector<std::pair<int, int>> pairs; // (expert, token)
    {
        std::mt19937 g2(seed + 102);
        std::uniform_real_distribution<float> ud2(0.0f, 1.0f);
        for (int t = 0; t < T; ++t) {
            for (int e = 0; e < kExperts; ++e) score[e] = ud2(g2);
            std::partial_sort(idx.begin(), idx.begin() + kTopK, idx.end(),
                              [&](int x, int y) { return score[x] > score[y]; });
            for (int k = 0; k < kTopK; ++k) {
                const float w = 1.0f / kTopK; // pesi uniformi (deterministici)
                pairs.emplace_back(idx[k], t);
                r.sorted_w[pairs.size() - 1] = w;
            }
        }
    }
    std::stable_sort(pairs.begin(), pairs.end());
    r.exp_cnt.assign(kExperts, 0);
    for (auto& p : pairs) r.exp_cnt[p.first]++;
    r.exp_off[0] = 0;
    for (int e = 0; e < kExperts; ++e) r.exp_off[e + 1] = r.exp_off[e] + r.exp_cnt[e];
    int na = 0;
    for (int e = 0; e < kExperts; ++e) if (r.exp_cnt[e] > 0) r.active_exp[na++] = e;
    r.num_active = na;
    std::vector<int> cur(kExperts, 0);
    for (size_t i = 0; i < pairs.size(); ++i) {
        const int e = pairs[i].first;
        const size_t slot = r.exp_off[e] + cur[e]++;
        r.sorted_tok[slot] = pairs[i].second;
    }
    return r;
}

// Una configurazione MoE completa per un T dato (pesi sintetici + routing + workspace).
struct MoeCfg {
    MoeWeights w;
    MoeWorkspace ws;
    __half* x_f16 = nullptr;      // ownership
    int T = 0;
    Routing rt;
    size_t bytes = 0;

    void alloc(int T_, uint32_t seed, cudaStream_t stream) {
        T = T_;
        rt = make_routing(T, seed);
        const size_t max_pairs = (size_t)T * kTopK;
        // pesi sintetici (deterministici): code/scales U8, s2 FP32
        LAB_CHECK(cudaMalloc(&w.gate_up_codes, (size_t)kExperts * 1024 * 1024));
        LAB_CHECK(cudaMalloc(&w.gate_up_scales, (size_t)kExperts * 1024 * 128));
        LAB_CHECK(cudaMalloc(&w.down_codes, (size_t)kExperts * 2048 * 256));
        LAB_CHECK(cudaMalloc(&w.down_scales, (size_t)kExperts * 2048 * 32));
        LAB_CHECK(cudaMalloc(&w.gate_s2, kExperts * 4));
        LAB_CHECK(cudaMalloc(&w.up_s2, kExperts * 4));
        LAB_CHECK(cudaMalloc(&w.down_s2, kExperts * 4));
        bytes += (size_t)kExperts * (1024 * 1024 + 1024 * 128 + 2048 * 256 + 2048 * 32) + 3 * kExperts * 4;
        std::vector<uint8_t> h_uc((size_t)kExperts * 1024 * 1024), h_us((size_t)kExperts * 1024 * 128);
        std::vector<uint8_t> h_dc((size_t)kExperts * 2048 * 256), h_ds((size_t)kExperts * 2048 * 32);
        std::mt19937 g(seed + 201);
        for (auto& v : h_uc) v = (uint8_t)(g() & 0x3f);       // code NVFP4 bounded
        for (auto& v : h_us) v = (uint8_t)(0x30 + (g() & 0xf)); // scale UE4M3 ~ 1.0
        for (auto& v : h_dc) v = (uint8_t)(g() & 0x3f);
        for (auto& v : h_ds) v = (uint8_t)(0x30 + (g() & 0xf));
        std::vector<float> h_s2(kExperts);
        for (auto& v : h_s2) v = 0.01f;
        LAB_CHECK(cudaMemcpy(w.gate_up_codes, h_uc.data(), h_uc.size(), cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.gate_up_scales, h_us.data(), h_us.size(), cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.down_codes, h_dc.data(), h_dc.size(), cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.down_scales, h_ds.data(), h_ds.size(), cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.gate_s2, h_s2.data(), kExperts * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.up_s2, h_s2.data(), kExperts * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.down_s2, h_s2.data(), kExperts * 4, cudaMemcpyHostToDevice));
        // input FP16 pre-convertito (come ws.x_f16 upstream: [64, 2048] clamped)
        LAB_CHECK(cudaMalloc(&x_f16, (size_t)64 * kHidden * 2));
        bytes += (size_t)64 * kHidden * 2;
        std::vector<__half> hx((size_t)64 * kHidden);
        std::mt19937 gh(seed + 202);
        std::normal_distribution<float> nd(0.0f, 1.0f);
        for (auto& v : hx) v = __float2half_rn(0.25f * nd(gh));
        LAB_CHECK(cudaMemcpy(x_f16, hx.data(), hx.size() * 2, cudaMemcpyHostToDevice));
        // workspace
        LAB_CHECK(cudaMalloc(&ws.x_f16, 0)); // puntato a x_f16 (niente malloc)
        ws.x_f16 = x_f16;
        LAB_CHECK(cudaMalloc(&ws.inter, max_pairs * kMoeFF * 2));
        // out_f32 indicizzato da sp = indice coppia ORDINATA (< T*8): come
        // engine.cu d_of2 = 64*kTopK*kHidden*4 (il kernel DN scrive
        // out_sorted_f32[sp*kHidden], non [token*kHidden]).
        LAB_CHECK(cudaMalloc((void**)&ws.out_f32, max_pairs * kHidden * 4));
        LAB_CHECK(cudaMalloc(&ws.exp_cnt, kExperts * 4));
        LAB_CHECK(cudaMalloc(&ws.exp_off, (kExperts + 1) * 4));
        LAB_CHECK(cudaMalloc(&ws.exp_cur, 2 * kExperts * 4)); // [0]=coda GU, [1]=coda DN
        LAB_CHECK(cudaMalloc(&ws.active_exp, kExperts * 4));
        LAB_CHECK(cudaMalloc(&ws.num_active, 4));
        LAB_CHECK(cudaMalloc(&ws.sorted_tok, max_pairs * 4));
        LAB_CHECK(cudaMalloc(&ws.sorted_w, max_pairs * 4));
        bytes += max_pairs * kMoeFF * 2 + max_pairs * (size_t)kHidden * 4 +
                 (2 * kExperts + kExperts + 1 + kExperts + 1 + 2 * max_pairs) * 4;
        LAB_CHECK(cudaMemcpy(ws.exp_cnt, rt.exp_cnt.data(), kExperts * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(ws.exp_off, rt.exp_off.data(), (kExperts + 1) * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(ws.active_exp, rt.active_exp.data(), kExperts * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(ws.num_active, &rt.num_active, 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(ws.sorted_tok, rt.sorted_tok.data(), max_pairs * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(ws.sorted_w, rt.sorted_w.data(), max_pairs * 4, cudaMemcpyHostToDevice));
        if (std::getenv("MOE_DBG_PTR")) {
            std::fprintf(stderr,
                "ptrs: inter=%p out_f32=%p exp_cnt=%p exp_off=%p exp_cur=%p "
                "active_exp=%p num_active=%p sorted_tok=%p sorted_w=%p x_f16=%p\n",
                (void*)ws.inter, (void*)ws.out_f32, (void*)ws.exp_cnt,
                (void*)ws.exp_off, (void*)ws.exp_cur, (void*)ws.active_exp,
                (void*)ws.num_active, (void*)ws.sorted_tok, (void*)ws.sorted_w,
                (void*)ws.x_f16);
        }
        (void)stream;
    }
    void free_all() {
        cudaFree(w.gate_up_codes); cudaFree(w.gate_up_scales);
        cudaFree(w.down_codes); cudaFree(w.down_scales);
        cudaFree(w.gate_s2); cudaFree(w.up_s2); cudaFree(w.down_s2);
        cudaFree(x_f16);
        cudaFree(ws.inter); cudaFree(ws.out_f32); cudaFree(ws.exp_cnt);
        cudaFree(ws.exp_off); cudaFree(ws.exp_cur); cudaFree(ws.active_exp);
        cudaFree(ws.num_active); cudaFree(ws.sorted_tok); cudaFree(ws.sorted_w);
    }
};

// Configurazione prefill mode 9: pesi routed NVFP4 + router/shared expert +
// workspace completo (template engine.cu test) + shared_big_ws 960 MiB come
// produzione. run_shared=false nel banco A/B (isola il knob tc05); il pass
// subprof usa run_shared=true per il breakdown delle stage.
struct PrefillCfg {
    MoeWeights w;
    MoeWorkspace ws;
    cublasHandle_t cublas = nullptr;
    __nv_bfloat16* x_in = nullptr;
    __nv_bfloat16* out = nullptr;
    __nv_bfloat16* fp8_scratch = nullptr;
    void* big_ws = nullptr;
    int T = 0;
    size_t bytes = 0;

    void alloc(int T_, uint32_t seed, cudaStream_t stream) {
        T = T_;
        const size_t max_pairs = (size_t)T * kTopK;
        const cublasStatus_t cst = cublasCreate(&cublas);
        if (cst != CUBLAS_STATUS_SUCCESS) {
            std::fprintf(stderr, "cublasCreate fallito: %d\n", (int)cst);
            std::exit(2);
        }
        // pesi routed NVFP4 sintetici (stesso layout del decode, seed diverso)
        LAB_CHECK(cudaMalloc(&w.gate_up_codes, (size_t)kExperts * 1024 * 1024));
        LAB_CHECK(cudaMalloc(&w.gate_up_scales, (size_t)kExperts * 1024 * 128));
        LAB_CHECK(cudaMalloc(&w.down_codes, (size_t)kExperts * 2048 * 256));
        LAB_CHECK(cudaMalloc(&w.down_scales, (size_t)kExperts * 2048 * 32));
        LAB_CHECK(cudaMalloc(&w.gate_s2, kExperts * 4));
        LAB_CHECK(cudaMalloc(&w.up_s2, kExperts * 4));
        LAB_CHECK(cudaMalloc(&w.down_s2, kExperts * 4));
        bytes += (size_t)kExperts * (1024 * 1024 + 1024 * 128 + 2048 * 256 + 2048 * 32) + 3 * kExperts * 4;
        std::vector<uint8_t> h_uc((size_t)kExperts * 1024 * 1024), h_us((size_t)kExperts * 1024 * 128);
        std::vector<uint8_t> h_dc((size_t)kExperts * 2048 * 256), h_ds((size_t)kExperts * 2048 * 32);
        std::mt19937 g(seed + 301);
        for (auto& v : h_uc) v = (uint8_t)(g() & 0x3f);
        for (auto& v : h_us) v = (uint8_t)(0x30 + (g() & 0xf));
        for (auto& v : h_dc) v = (uint8_t)(g() & 0x3f);
        for (auto& v : h_ds) v = (uint8_t)(0x30 + (g() & 0xf));
        std::vector<float> h_s2(kExperts, 0.01f);
        LAB_CHECK(cudaMemcpy(w.gate_up_codes, h_uc.data(), h_uc.size(), cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.gate_up_scales, h_us.data(), h_us.size(), cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.down_codes, h_dc.data(), h_dc.size(), cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.down_scales, h_ds.data(), h_ds.size(), cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.gate_s2, h_s2.data(), kExperts * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.up_s2, h_s2.data(), kExperts * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.down_s2, h_s2.data(), kExperts * 4, cudaMemcpyHostToDevice));
        // router_gate [256, 2048] + shared_expert_gate [2048] BF16
        LAB_CHECK(cudaMalloc(&w.router_gate, (size_t)kExperts * kHidden * 2));
        LAB_CHECK(cudaMalloc(&w.shared_expert_gate, kHidden * 2));
        bytes += (size_t)kExperts * kHidden * 2 + kHidden * 2;
        // shared expert BF16 (pass subprof run_shared=true)
        LAB_CHECK(cudaMalloc(&w.shared_gate.bf16, (size_t)kSharedFF * kHidden * 2));
        w.shared_gate.N = kSharedFF; w.shared_gate.K = kHidden; w.shared_gate.dtype = DenseDType::BF16;
        LAB_CHECK(cudaMalloc(&w.shared_up.bf16, (size_t)kSharedFF * kHidden * 2));
        w.shared_up.N = kSharedFF; w.shared_up.K = kHidden; w.shared_up.dtype = DenseDType::BF16;
        LAB_CHECK(cudaMalloc(&w.shared_down.bf16, (size_t)kHidden * kSharedFF * 2));
        w.shared_down.N = kHidden; w.shared_down.K = kSharedFF; w.shared_down.dtype = DenseDType::BF16;
        bytes += 2 * (size_t)kSharedFF * kHidden * 2 + (size_t)kHidden * kSharedFF * 2;
        std::vector<__nv_bfloat16> h_rg((size_t)kExperts * kHidden), h_seg(kHidden);
        std::vector<__nv_bfloat16> h_sgu((size_t)kSharedFF * kHidden), h_sgu2((size_t)kSharedFF * kHidden);
        std::vector<__nv_bfloat16> h_sdn((size_t)kHidden * kSharedFF);
        std::mt19937 gr(seed + 302);
        std::normal_distribution<float> nd(0.0f, 0.1f);
        for (auto& v : h_rg)  v = __float2bfloat16_rn(nd(gr));
        for (auto& v : h_seg) v = __float2bfloat16_rn(1.0f + 0.01f * nd(gr));
        for (auto& v : h_sgu)  v = __float2bfloat16_rn(0.1f * nd(gr));
        for (auto& v : h_sgu2) v = __float2bfloat16_rn(0.1f * nd(gr));
        for (auto& v : h_sdn)  v = __float2bfloat16_rn(0.1f * nd(gr));
        LAB_CHECK(cudaMemcpy(w.router_gate, h_rg.data(), h_rg.size() * 2, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.shared_expert_gate, h_seg.data(), h_seg.size() * 2, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.shared_gate.bf16, h_sgu.data(), h_sgu.size() * 2, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.shared_up.bf16, h_sgu2.data(), h_sgu2.size() * 2, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(w.shared_down.bf16, h_sdn.data(), h_sdn.size() * 2, cudaMemcpyHostToDevice));
        // workspace prefill (campi usati da run_moe_prefill_tcgen05_nvfp4 mode 9)
        LAB_CHECK(cudaMalloc(&ws.router_logits, (size_t)T * kExperts * 4));
        LAB_CHECK(cudaMalloc(&ws.topk_ids, max_pairs * 4));
        LAB_CHECK(cudaMalloc(&ws.topk_weights, max_pairs * 4));
        LAB_CHECK(cudaMalloc(&ws.exp_cnt, kExperts * 4));
        LAB_CHECK(cudaMalloc(&ws.exp_off, (kExperts + 1) * 4));
        LAB_CHECK(cudaMalloc(&ws.exp_cur, kExperts * 4));
        LAB_CHECK(cudaMalloc(&ws.active_exp, kExperts * 4));
        LAB_CHECK(cudaMalloc(&ws.num_active, 4));
        LAB_CHECK(cudaMalloc(&ws.sorted_tok, max_pairs * 4));
        LAB_CHECK(cudaMalloc(&ws.sorted_w, max_pairs * 4));
        LAB_CHECK(cudaMalloc(&ws.pair_to_sorted, max_pairs * 4));
        LAB_CHECK(cudaMalloc(&ws.d_act_off, kExperts * 4));
        LAB_CHECK(cudaMalloc(&ws.d_sf_off, kExperts * 4));
        LAB_CHECK(cudaMalloc(&ws.d_row_to_er, (max_pairs + (size_t)kExperts * 16) * 4));
        LAB_CHECK(cudaHostAlloc(&ws.h_meta_pinned, (size_t)3 * kExperts * 4, cudaHostAllocDefault));
        LAB_CHECK(cudaHostAlloc(&ws.h_row_to_er, (max_pairs + (size_t)kExperts * 16) * 4, cudaHostAllocDefault));
        LAB_CHECK(cudaMalloc(&ws.sh_gate, (size_t)T * kSharedFF * 2));
        LAB_CHECK(cudaMalloc(&ws.sh_up, (size_t)T * kSharedFF * 2));
        LAB_CHECK(cudaMalloc(&ws.sh_down, (size_t)T * kHidden * 2));
        LAB_CHECK(cudaMalloc(&ws.sh_gate_s, (size_t)T * 4));
        bytes += (size_t)T * kExperts * 4 + 10 * max_pairs * 4 +
                 (2 * kExperts + kExperts + 1 + kExperts + 1) * 4 +
                 2 * (size_t)T * kSharedFF * 2 + (size_t)T * kHidden * 2 + (size_t)T * 4;
        // input/output BF16 + scratch + shared_big_ws
        LAB_CHECK(cudaMalloc(&x_in, (size_t)T * kHidden * 2));
        LAB_CHECK(cudaMalloc(&out, (size_t)T * kHidden * 2));
        LAB_CHECK(cudaMalloc(&fp8_scratch, (size_t)64 << 20));
        LAB_CHECK(cudaMalloc(&big_ws, kSharedBigBytes));
        bytes += 2 * (size_t)T * kHidden * 2 + ((size_t)64 << 20) + kSharedBigBytes;
        std::vector<__nv_bfloat16> hx((size_t)T * kHidden);
        std::mt19937 gx(seed + 303);
        std::normal_distribution<float> ndx(0.0f, 1.0f);
        for (auto& v : hx) v = __float2bfloat16_rn(ndx(gx));
        LAB_CHECK(cudaMemcpy(x_in, hx.data(), hx.size() * 2, cudaMemcpyHostToDevice));
        (void)stream;
    }
    void free_all() {
        cublasDestroy(cublas);
        cudaFree(w.gate_up_codes); cudaFree(w.gate_up_scales);
        cudaFree(w.down_codes); cudaFree(w.down_scales);
        cudaFree(w.gate_s2); cudaFree(w.up_s2); cudaFree(w.down_s2);
        cudaFree(w.router_gate); cudaFree(w.shared_expert_gate);
        cudaFree(w.shared_gate.bf16); cudaFree(w.shared_up.bf16); cudaFree(w.shared_down.bf16);
        cudaFree(ws.router_logits); cudaFree(ws.topk_ids); cudaFree(ws.topk_weights);
        cudaFree(ws.exp_cnt); cudaFree(ws.exp_off); cudaFree(ws.exp_cur);
        cudaFree(ws.active_exp); cudaFree(ws.num_active);
        cudaFree(ws.sorted_tok); cudaFree(ws.sorted_w); cudaFree(ws.pair_to_sorted);
        cudaFree(ws.d_act_off); cudaFree(ws.d_sf_off); cudaFree(ws.d_row_to_er);
        cudaFreeHost(ws.h_meta_pinned); cudaFreeHost(ws.h_row_to_er);
        cudaFree(ws.sh_gate); cudaFree(ws.sh_up); cudaFree(ws.sh_down); cudaFree(ws.sh_gate_s);
        cudaFree(x_in); cudaFree(out); cudaFree(fp8_scratch); cudaFree(big_ws);
    }
};

// Launch GU/DN con griglia P. Coda dinamica on (default): contatore azzerato
// per rep (produzione: q_gu=&exp_cur[0], q_dn=&exp_cur[1]; qui contatori
// distinti [0] e [256], semantica identica). warps=2: template <2,...> con 64
// thread e FUSE_X=false (specularmente alla produzione PICO_MOE_WARPS=2).
auto make_gu(MoeCfg& c, int P, int warps = 1, bool dynq = true) {
    return [&c, P, warps, dynq](cudaStream_t st) {
        if (dynq) LAB_CHECK(cudaMemsetAsync(c.ws.exp_cur, 0, kExperts * 4, st)); // coda GU
        if (warps == 1) {
            k_moe_nvfp4_gate_up_nosmem_v8_persist<1, 1, false, true>
                <<<P, 32, 0, st>>>(c.w.gate_up_codes, c.w.gate_up_scales, c.w.gate_s2,
                                   c.w.up_s2, c.ws.x_f16, c.ws.active_exp,
                                   c.ws.num_active, c.ws.exp_cnt, c.ws.exp_off,
                                   c.ws.sorted_tok, reinterpret_cast<__half*>(c.ws.inter),
                                   dynq ? &c.ws.exp_cur[0] : nullptr);
        } else {
            k_moe_nvfp4_gate_up_nosmem_v8_persist<2, 1, false, false>
                <<<P, 64, 0, st>>>(c.w.gate_up_codes, c.w.gate_up_scales, c.w.gate_s2,
                                   c.w.up_s2, c.ws.x_f16, c.ws.active_exp,
                                   c.ws.num_active, c.ws.exp_cnt, c.ws.exp_off,
                                   c.ws.sorted_tok, reinterpret_cast<__half*>(c.ws.inter),
                                   dynq ? &c.ws.exp_cur[0] : nullptr);
        }
    };
}
auto make_dn(MoeCfg& c, int P, int warps = 1, bool dynq = true) {
    return [&c, P, warps, dynq](cudaStream_t st) {
        if (dynq) LAB_CHECK(cudaMemsetAsync(c.ws.exp_cur + kExperts, 0, kExperts * 4, st)); // coda DN
        if (warps == 1) {
            k_moe_nvfp4_down_nosmem_v8_persist<1, 1, false>
                <<<P, 32, 0, st>>>(c.w.down_codes, c.w.down_scales, c.w.down_s2,
                                   reinterpret_cast<const __half*>(c.ws.inter), c.ws.active_exp, c.ws.num_active,
                                   c.ws.exp_cnt, c.ws.exp_off, c.ws.sorted_w,
                                   c.ws.out_f32, dynq ? &c.ws.exp_cur[kExperts] : nullptr);
        } else {
            k_moe_nvfp4_down_nosmem_v8_persist<2, 1, false>
                <<<P, 64, 0, st>>>(c.w.down_codes, c.w.down_scales, c.w.down_s2,
                                   reinterpret_cast<const __half*>(c.ws.inter), c.ws.active_exp, c.ws.num_active,
                                   c.ws.exp_cnt, c.ws.exp_off, c.ws.sorted_w,
                                   c.ws.out_f32, dynq ? &c.ws.exp_cur[kExperts] : nullptr);
        }
    };
}

} // namespace

int main(int argc, char** argv) {
    Args a;
    if (!parse_args(argc, argv, a)) return 2;

    DeviceInfo d;
    d.query();
    d.print();
    MemGate g = mem_gate(4096, 2048, 1.0);
    std::printf("mem gate: %s (avail=%ld MiB swapfree=%ld MiB cudaFree=%.2f GiB)\n",
                g.ok ? g.reason.c_str() : g.reason.c_str(), g.mem_available_mb,
                g.swap_free_mb, g.cuda_free_gib);
    if (!g.ok && !a.force) { std::printf("gate fallito: usare --force\n"); return 3; }

    cudaStream_t stream;
    LAB_CHECK(cudaStreamCreate(&stream));
    gpu_warmup(2000); // burn clock più lungo: i kernel MoE sono corti e il DVFS di Thor deriva

    Csv csv;
    if (!a.csv_path.empty()) {
        csv.open(a.csv_path);
        csv.header_row({"family", "stage", "cfg", "variant", "rep", "ms",
                        "aux1", "aux2", "aux3", "note"});
    }

    if (a.occupancy) {
        print_occupancy("gu_persist<1,1,F,T>",
                        k_moe_nvfp4_gate_up_nosmem_v8_persist<1, 1, false, true>, 32, 0);
        print_occupancy("dn_persist<1,1,F>",
                        k_moe_nvfp4_down_nosmem_v8_persist<1, 1, false>, 32, 0);
    }

    bool ok = true;
    if (!a.prefill) for (int T : a.ts) {
        if (T < 1 || T > 64) { std::printf("T=%d saltato (fuori 1..64)\n", T); continue; }
        MoeCfg c;
        c.alloc(T, a.seed, stream);
        std::printf("T=%d: num_active=%d pesi+ws ~%.0f MiB\n", T, c.rt.num_active,
                    c.bytes / 1048576.0);
        gpu_warmup(700); // ri-stabilizza il clock prima di ogni T (il DVFS deriva tra le configurazioni)
        const int base = 336; // default v0.14.0
        // sanity: la baseline deve stare nella lista candidate
        std::vector<int> cands;
        for (int P : a.pctas) if (P != base) cands.push_back(P);
        if (std::find(a.pctas.begin(), a.pctas.end(), base) == a.pctas.end())
            cands.insert(cands.begin(), base);

        std::map<int, double> dn_delta; // delta mediana per P (stage dn)
        auto sweep = [&](const char* stage, auto make) {
            auto fbase = make(base);
            for (int P : cands) {
                if (P == base) continue;
                auto f = make(P);
                ABStats ab = ab_bench((std::string(stage) + " P=" + std::to_string(base)).c_str(),
                                      fbase, (std::string(stage) + " P=" + std::to_string(P)).c_str(),
                                      f, a.warmup, a.reps, stream);
                double delta = (ab.a.median > 0 && ab.b.median > 0)
                                   ? (ab.b.median / ab.a.median - 1.0) * 100.0 : 0.0;
                if (std::string(stage) == "dn") dn_delta[P] = delta;
                csv.row({"moe", stage, std::to_string(T), "P=" + std::to_string(P),
                         "-", std::to_string(delta), std::to_string(ab.a.median),
                         std::to_string(ab.b.median), "",
                         ab.a.contaminated || ab.b.contaminated ? "cv!" : ""});
            }
        };
        if (a.do_gu) sweep("gu", [&](int P) { return make_gu(c, P); });
        if (a.do_dn) sweep("dn", [&](int P) { return make_dn(c, P); });

        // Miglior P per DN (min delta mediana): usato per pair misto e varianti.
        int best_dn = base;
        double best_dn_delta = 0.0;
        for (auto& [P, d] : dn_delta)
            if (d < best_dn_delta) { best_dn_delta = d; best_dn = P; }

        if (a.do_pair) {
            // coppia GU+DN omogenea: baseline vs candidati (stessa P su entrambi)
            auto fpair_base = [&](cudaStream_t st) { make_gu(c, base)(st); make_dn(c, base)(st); };
            for (int P : cands) {
                if (P == base) continue;
                auto fpair = [&](cudaStream_t st) { make_gu(c, P)(st); make_dn(c, P)(st); };
                ABStats ab = ab_bench(("pair P=" + std::to_string(base)).c_str(), fpair_base,
                                      ("pair P=" + std::to_string(P)).c_str(), fpair,
                                      a.warmup, a.reps, stream);
                double delta = (ab.a.median > 0 && ab.b.median > 0)
                                   ? (ab.b.median / ab.a.median - 1.0) * 100.0 : 0.0;
                csv.row({"moe", "pair", std::to_string(T), "P=" + std::to_string(P),
                         "-", std::to_string(delta), std::to_string(ab.a.median),
                         std::to_string(ab.b.median), "",
                         ab.a.contaminated || ab.b.contaminated ? "cv!" : ""});
            }
            // Pair MISTO: GU=336 (baseline) + DN=candidato — "combinare i migliori"
            for (int P : cands) {
                if (P == base) continue;
                auto fpairx = [&](cudaStream_t st) { make_gu(c, base)(st); make_dn(c, P)(st); };
                ABStats ab = ab_bench(("pairx P=" + std::to_string(base)).c_str(), fpair_base,
                                      ("pairx P=" + std::to_string(P)).c_str(), fpairx,
                                      a.warmup, a.reps, stream);
                double delta = (ab.a.median > 0 && ab.b.median > 0)
                                   ? (ab.b.median / ab.a.median - 1.0) * 100.0 : 0.0;
                csv.row({"moe", "pairx", std::to_string(T), "P=" + std::to_string(P),
                         "-", std::to_string(delta), std::to_string(ab.a.median),
                         std::to_string(ab.b.median), "",
                         ab.a.contaminated || ab.b.contaminated ? "cv!" : ""});
            }
            // Varianti: 2 warp/CTA su ogni DN candidato e coda dinamica off sul
            // miglior DN (stesso calcolo, solo scheduling).
            for (int P : cands) {
                if (P == base) continue;
                auto fpair_w2 = [&](cudaStream_t st) { make_gu(c, base)(st); make_dn(c, P, 2)(st); };
                ABStats ab = ab_bench(("pairx P=" + std::to_string(base)).c_str(), fpair_base,
                                      ("pairx P=" + std::to_string(P) + " w2").c_str(), fpair_w2,
                                      a.warmup, a.reps, stream);
                double delta = (ab.a.median > 0 && ab.b.median > 0)
                                   ? (ab.b.median / ab.a.median - 1.0) * 100.0 : 0.0;
                csv.row({"moe", "pairx-w2", std::to_string(T), "P=" + std::to_string(P),
                         "-", std::to_string(delta), std::to_string(ab.a.median),
                         std::to_string(ab.b.median), "",
                         ab.a.contaminated || ab.b.contaminated ? "cv!" : ""});
            }
            if (best_dn != base) {
                auto fpair_noq = [&](cudaStream_t st) {
                    make_gu(c, base, 1, false)(st); make_dn(c, best_dn, 1, false)(st); };
                ABStats ab = ab_bench(("pairx-noq P=" + std::to_string(base)).c_str(), fpair_base,
                                      ("pairx-noq P=" + std::to_string(best_dn)).c_str(), fpair_noq,
                                      a.warmup, a.reps, stream);
                double delta = (ab.a.median > 0 && ab.b.median > 0)
                                   ? (ab.b.median / ab.a.median - 1.0) * 100.0 : 0.0;
                csv.row({"moe", "pairx-noq", std::to_string(T), "P=" + std::to_string(best_dn),
                         "-", std::to_string(delta), std::to_string(ab.a.median),
                         std::to_string(ab.b.median), "",
                         ab.a.contaminated || ab.b.contaminated ? "cv!" : ""});
            }
        }

        // correttezza: inter della baseline vs candidato (stessi input)
        {
            const size_t n_el = (size_t)T * kTopK * kMoeFF;
            std::vector<__half> h_i0(n_el), h_i1(n_el);
            std::vector<float> f0(n_el), f1(n_el);
            make_gu(c, base)(stream);
            LAB_CHECK(cudaStreamSynchronize(stream));
            LAB_CHECK(cudaMemcpy(h_i0.data(), c.ws.inter, n_el * 2, cudaMemcpyDeviceToHost));
            for (size_t i = 0; i < n_el; ++i) f0[i] = __half2float(h_i0[i]);
            for (int P : cands) {
                if (P == base) continue;
                make_gu(c, P)(stream);
                LAB_CHECK(cudaStreamSynchronize(stream));
                LAB_CHECK(cudaMemcpy(h_i1.data(), c.ws.inter, n_el * 2, cudaMemcpyDeviceToHost));
                for (size_t i = 0; i < n_el; ++i) f1[i] = __half2float(h_i1[i]);
                CmpResult r = compare_f32(f0.data(), f1.data(), n_el,
                                          a.tol_abs, a.tol_rel);
                std::printf("T=%d GU correttezza P=%d vs %d: max|d|=%.3e -> %s\n", T, P,
                            base, r.max_abs, r.pass ? "PASS" : "FAIL");
                ok = ok && r.pass;
                csv.row({"moe", "gu-cmp", std::to_string(T), "P=" + std::to_string(P),
                         "-", std::to_string(r.max_abs), "", "", "",
                         r.pass ? "PASS" : "FAIL"});
            }
            // DN: out_f32 (ordine sorted-pair) baseline vs candidato dopo GU+DN
            const size_t n_out = (size_t)T * kTopK * kHidden;
            std::vector<float> o0(n_out), o1(n_out);
            {
                auto fbase = [&](cudaStream_t st) { make_gu(c, base)(st); make_dn(c, base)(st); };
                fbase(stream);
                LAB_CHECK(cudaStreamSynchronize(stream));
                LAB_CHECK(cudaMemcpy(o0.data(), c.ws.out_f32, n_out * 4, cudaMemcpyDeviceToHost));
                for (int P : cands) {
                    if (P == base) continue;
                    auto fp = [&](cudaStream_t st) { make_gu(c, P)(st); make_dn(c, P)(st); };
                    fp(stream);
                    LAB_CHECK(cudaStreamSynchronize(stream));
                    LAB_CHECK(cudaMemcpy(o1.data(), c.ws.out_f32, n_out * 4, cudaMemcpyDeviceToHost));
                    CmpResult r = compare_f32(o0.data(), o1.data(), n_out,
                                              a.tol_abs, a.tol_rel);
                    std::printf("T=%d DN correttezza P=%d vs %d: max|d|=%.3e -> %s\n", T, P,
                                base, r.max_abs, r.pass ? "PASS" : "FAIL");
                    ok = ok && r.pass;
                    csv.row({"moe", "dn-cmp", std::to_string(T), "P=" + std::to_string(P),
                             "-", std::to_string(r.max_abs), "", "", "",
                             r.pass ? "PASS" : "FAIL"});
                }
                // Varianti del miglior DN (w2 / no-dynq) vs baseline: stesso calcolo
                if (best_dn != base) {
                    struct V { const char* tag; int w; bool dq; };
                    const V vs[] = {{"w2", 2, true}, {"noq", 1, false}};
                    for (const auto& v : vs) {
                        auto fv = [&](cudaStream_t st) {
                            make_gu(c, base, 1, v.dq)(st);
                            make_dn(c, best_dn, v.w, v.dq)(st);
                        };
                        fv(stream);
                        LAB_CHECK(cudaStreamSynchronize(stream));
                        LAB_CHECK(cudaMemcpy(o1.data(), c.ws.out_f32, n_out * 4, cudaMemcpyDeviceToHost));
                        CmpResult r = compare_f32(o0.data(), o1.data(), n_out,
                                                  a.tol_abs, a.tol_rel);
                        std::printf("T=%d DN-%s correttezza P=%d vs %d: max|d|=%.3e -> %s\n",
                                    T, v.tag, best_dn, base, r.max_abs, r.pass ? "PASS" : "FAIL");
                        ok = ok && r.pass;
                        csv.row({"moe", std::string("dn-") + v.tag + "-cmp", std::to_string(T),
                                 "P=" + std::to_string(best_dn), "-", std::to_string(r.max_abs),
                                 "", "", "", r.pass ? "PASS" : "FAIL"});
                    }
                }
            }
        }
        c.free_all();
    }

    // ---- Stage prefill mode 9 (T03) ----------------------------------------
    if (a.prefill) {
        const bool sup = lt_nvfp4_grouped_supported();
        std::printf("prefill: lt_nvfp4_grouped_supported=%d -> mode %d\n",
                    (int)sup, sup ? 9 : 5);
        setenv("PICO_SUBPROF", "1", 1); // breakdown stage (static lazy: letto alla prima chiamata)
        for (int Tp : a.pts) {
            PrefillCfg c;
            c.alloc(Tp, a.seed, stream);
            std::printf("prefill T=%d: ~%.0f MiB\n", Tp, c.bytes / 1048576.0);
            // router+topk come in moe_forward (T>64): run_moe_prefill con
            // l2_prep_tile=0 NON li esegue — il chiamante li prepara una
            // volta; dentro ogni call count_and_prefix/scatter_pairs rigira
            // da topk_ids. Senza questo, routing degenere (sm=0 lg=1).
            bf16_linear_f32out(c.cublas, c.w.router_gate, c.x_in, c.ws.router_logits,
                               Tp, kExperts, kHidden, stream);
            k_moe_router_topk8_warp<<<(Tp + 7) / 8, 256, 0, stream>>>(
                c.ws.router_logits, c.ws.topk_ids, c.ws.topk_weights, Tp);
            LAB_CHECK(cudaStreamSynchronize(stream));
            gpu_warmup(700);
            auto call = [&](int P, int ov, bool shared) {
                return [&c, P, ov, shared](cudaStream_t st) {
                    g_moe_m9_tc_ctas = P;
                    g_moe_m9_tc_timing_ov = ov;
                    run_moe_prefill_tcgen05_nvfp4(c.cublas, c.w, c.ws, c.x_in,
                                                 c.fp8_scratch, shared, c.out,
                                                 c.big_ws, c.T, st);
                };
            };
            auto fbase_ov = call(0, 0, false); // auto: 12 CTA, early overlap
            auto fbase_sq = call(0, 2, false); // auto: 14 CTA, seriale
            // out baseline (riferimento correttezza) + split expert
            const size_t n_out = (size_t)Tp * kHidden;
            std::vector<float> o0(n_out), o1(n_out);
            fbase_ov(stream);
            LAB_CHECK(cudaStreamSynchronize(stream));
            {
                std::vector<__nv_bfloat16> h(n_out);
                LAB_CHECK(cudaMemcpy(h.data(), c.out, n_out * 2, cudaMemcpyDeviceToHost));
                for (size_t i = 0; i < n_out; ++i) o0[i] = __bfloat162float(h[i]);
            }
            std::printf("prefill T=%d: n_small=%d n_large=%d large_rows=%d\n", Tp,
                        g_moe_m9_n_small, g_moe_m9_n_large, g_moe_m9_large_rows);
            for (int P : a.pfctas) {
                char aux[64];
                std::snprintf(aux, sizeof(aux), "sm=%d lg=%d",
                              g_moe_m9_n_small, g_moe_m9_n_large);
                // overlap: baseline auto(12) vs P CTA (P=12 == auto, saltato)
                if (P != 12) {
                    auto fp = call(P, 0, false);
                    ABStats ab = ab_bench("pf auto12-ov", fbase_ov,
                                          ("pf P=" + std::to_string(P) + "-ov").c_str(),
                                          fp, a.warmup, a.reps, stream);
                    double delta = (ab.a.median > 0 && ab.b.median > 0)
                                       ? (ab.b.median / ab.a.median - 1.0) * 100.0 : 0.0;
                    csv.row({"moe", "pf-ov", std::to_string(Tp), "P=" + std::to_string(P),
                             "-", std::to_string(delta), std::to_string(ab.a.median),
                             std::to_string(ab.b.median), aux,
                             ab.a.contaminated || ab.b.contaminated ? "cv!" : ""});
                }
                // seriale: baseline auto(14, seq) vs P CTA
                auto fp2 = call(P, 2, false);
                ABStats ab2 = ab_bench("pf auto14-seq", fbase_sq,
                                       ("pf P=" + std::to_string(P) + "-seq").c_str(),
                                       fp2, a.warmup, a.reps, stream);
                double delta2 = (ab2.a.median > 0 && ab2.b.median > 0)
                                    ? (ab2.b.median / ab2.a.median - 1.0) * 100.0 : 0.0;
                csv.row({"moe", "pf-seq", std::to_string(Tp), "P=" + std::to_string(P),
                         "-", std::to_string(delta2), std::to_string(ab2.a.median),
                         std::to_string(ab2.b.median), aux,
                         ab2.a.contaminated || ab2.b.contaminated ? "cv!" : ""});
            }
            // correttezza: out baseline vs ogni candidato (overlap e seriale)
            for (int P : a.pfctas) {
                for (int ov = 0; ov <= 2; ov += 2) {
                    if (ov == 0 && P == 12) continue;
                    auto fc = call(P, ov, false);
                    fc(stream);
                    LAB_CHECK(cudaStreamSynchronize(stream));
                    std::vector<__nv_bfloat16> h(n_out);
                    LAB_CHECK(cudaMemcpy(h.data(), c.out, n_out * 2, cudaMemcpyDeviceToHost));
                    for (size_t i = 0; i < n_out; ++i) o1[i] = __bfloat162float(h[i]);
                    CmpResult r = compare_f32(o0.data(), o1.data(), n_out, a.tol_abs, a.tol_rel);
                    std::printf("prefill T=%d correttezza P=%d %s vs auto: max|d|=%.3e -> %s\n",
                                Tp, P, ov == 0 ? "ov" : "seq", r.max_abs, r.pass ? "PASS" : "FAIL");
                    ok = ok && r.pass;
                    csv.row({"moe", "pf-cmp", std::to_string(Tp),
                             "P=" + std::to_string(P) + (ov == 0 ? "-ov" : "-seq"),
                             "-", std::to_string(r.max_abs), "", "", "",
                             r.pass ? "PASS" : "FAIL"});
                }
            }
            // pass subprof (solo T=2048: il breakdown scatta a T==2048):
            // 20 call per variante con run_shared=true -> una riga [subprof] ognuna
            if (Tp == 2048) {
                struct PV { int P; int ov; const char* tag; };
                const PV pvs[] = {{0, 0, "auto-ov"}, {16, 0, "16-ov"}, {20, 0, "20-ov"},
                                  {0, 2, "auto-seq"}, {20, 2, "20-seq"}};
                for (const auto& pv : pvs) {
                    std::fprintf(stderr, "[pf-subprof] BEGIN %s ctas=%d ov=%d (20 call, T=2048, shared)\n",
                                 pv.tag, pv.P, pv.ov);
                    auto f = call(pv.P, pv.ov, true);
                    for (int i = 0; i < 20; ++i) f(stream);
                    LAB_CHECK(cudaStreamSynchronize(stream));
                }
                std::fprintf(stderr, "[pf-subprof] END T=2048\n");
            }
            c.free_all();
        }
    }

    if (!a.manifest_path.empty()) {
        std::string s_pct;
        for (int P : a.pctas) { if (!s_pct.empty()) s_pct += ","; s_pct += std::to_string(P); }
        std::string s_t;
        for (int t : a.ts) { if (!s_t.empty()) s_t += ","; s_t += std::to_string(t); }
        std::string s_pt, s_pfc;
        for (int t : a.pts) { if (!s_pt.empty()) s_pt += ","; s_pt += std::to_string(t); }
        for (int t : a.pfctas) { if (!s_pfc.empty()) s_pfc += ","; s_pfc += std::to_string(t); }
        write_manifest(a.manifest_path, "moe", a.sha, a.branch, {
            {"ts", s_t}, {"pctas", s_pct}, {"reps", std::to_string(a.reps)},
            {"warmup", std::to_string(a.warmup)}, {"seed", std::to_string(a.seed)},
            {"tol", std::to_string(a.tol_abs) + "/" + std::to_string(a.tol_rel)},
            {"mem_gate", g.reason},
            {"stage", a.prefill ? "prefill" : "decode"},
            {"pt", s_pt}, {"pfctas", s_pfc},
        });
    }
    std::printf("lab-moe: %s\n", ok ? "OK" : "FAIL (correttezza)");
    LAB_CHECK(cudaStreamDestroy(stream));
    return ok ? 0 : 1;
}