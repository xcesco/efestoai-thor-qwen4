// ============================================================================
// lab_qsa.cu — Famiglia QSA: inventario Split-KV + candidati S (T04, item 2
// issue #33).
//
// Include il TU originale `kernels/qsa.cu` e lancia DIRETTAMENTE i template
//   - k_qsa_attn_t1_2w_split1_batch<S>            (decode T=1 batch, 2w)
//   - k_qsa_attn_sharedkv_mma_split1_batch<S>     (verify smallt batch)
//   - k_qsa_attn_tree_split1_batch<S>             (verify tree batch)
//   - k_qsa_attn_split2<S>                        (merge online-softmax + gate)
// bypassando le whitelist PICO_QSA_BSPLITS / PICO_QSA_VER_SPLITS (il percorso
// production resta intatto: VER_SPLITS {1,2,3,4,7,14} default 7; BSPLITS
// default 7 → <7> 2w per B>=2, <kQsaSplitsT1=28> altrimenti; trap noto:
// BSPLITS=10 ricade su <14> — valore non supportato silenziosamente).
//
// Surface:
//   t1   — decode T=1 batch; reference host fp32 con semantica
//          qsa_attn_t1_2w_body (ks sul punteggio f32, vs su p→half, l su p
//          f32, merge split2 = renormalizzazione + gate sigmoid).
//          Config: B × pos0 (511 = dense, 4097 = sparse con tail).
//   shkv — verify smallt batch (union blocks u8 + tail causale); reference
//          host fp32 (scale K/V applicate in HALF al load, p→half senza vs).
//          Config: U (512 = union selettiva, 0 = dense).
//   tree — verify tree batch (union u16 + past-tail + diag/anc via
//          tree_anc_mask/tree_grp_sel/qsa_tree_kv); SOLO equivalenza tra S
//          (niente reference separata: la meccanica union è coperta dalla
//          reference shkv; qui conta il knob S + il merge split2 vs direct).
//
// Uso:
//   lab-qsa --surface t1|shkv|tree [--b 1,8] [--pos0 511,4097] [--u 512,0]
//           [--blk 8] [--maxctx 4608] [--splits 1,7,10,14,20,28]
//           [--reps 7] [--warmup 2] [--seed 42] [--ab S1,S2]
//           [--csv PATH] [--manifest PATH] [--sha SHA] [--branch NAME]
//           [--no-ref] [--force] [--occupancy]
//           [--tol-ref-abs X --tol-ref-rel Y --tol-ab-abs X --tol-ab-rel Y]
//
// Correctness: reference host (t1/shkv) + equivalenza tra varianti S +
// top-1 (argmax per riga×head). Timing: CUDA events, warm-up, repliche,
// mediana/dispersione; --ab alterna l'ordine A/B a replica dispari.
// Rumore ordine atomico: il percorso attn QSA è atomic-free (atomicAdd solo
// negli hist/topk/build-union, non nei kernel misurati) → le union sono
// riempite direttamente dal lab (deterministiche).
// ============================================================================

#include "lab_util.cuh"
#include "qsa.cu" // TU originale (namespace pico) via -I$(SRC)/kernels

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <string>
#include <vector>

using namespace pico;

namespace {

enum Surf { SURF_T1, SURF_SHKV, SURF_TREE };

struct Args {
    std::string surface = "t1";
    std::vector<int> b_list = {1, 8};      // t1: cart esiano con pos0_list
    bool b_set = false;                    // shkv/tree: B = b_list[0] se dato, altrimenti 8
    std::vector<int> pos0_list = {511, 4097};
    bool pos0_set = false;
    std::vector<int> u_list = {512};       // shkv/tree: union blocks (0 = dense)
    int blk = 8;                           // shkv/tree (t1 ignorato)
    int maxctx = 4608;
    std::vector<int> splits;
    bool splits_set = false;
    int reps = 7;
    int warmup = 2;
    uint32_t seed = 42;
    bool ab = false;
    std::vector<std::string> ab_pair;
    std::string csv_path, manifest_path, sha = "unknown", branch = "unknown";
    bool do_ref = true;
    bool force = false;
    bool occupancy = false;
    double tol_ref_abs = 0.05, tol_ref_rel = 0.05;
    double tol_ab_abs = 0.016, tol_ab_rel = 0.01;
};

void usage() {
    std::printf(
        "lab-qsa --surface t1|shkv|tree [--b 1,8] [--pos0 511,4097] "
        "[--u 512,0] [--blk 8] [--maxctx 4608] [--splits 1,7,10,14,20,28] "
        "[--reps 7] [--warmup 2] [--seed 42] [--ab S1,S2] [--csv PATH] "
        "[--manifest PATH] [--sha SHA] [--branch NAME] [--no-ref] [--force] "
        "[--occupancy] [--tol-ref-abs X --tol-ref-rel Y --tol-ab-abs X "
        "--tol-ab-rel Y]\n");
}

// Liste int comma-separated (stesso helper di lab-df2, esteso a piu' campi).
void parse_int_list(const std::string& v, std::vector<int>& dst) {
    dst.clear();
    std::string t = v;
    size_t p;
    while ((p = t.find(',')) != std::string::npos) {
        dst.push_back(std::atoi(t.substr(0, p).c_str()));
        t = t.substr(p + 1);
    }
    if (!t.empty()) dst.push_back(std::atoi(t.c_str()));
}

bool parse_args(int argc, char** argv, Args& a) {
    for (int i = 1; i < argc; ++i) {
        std::string s = argv[i];
        auto need = [&](const char* nm) -> const char* {
            if (i + 1 >= argc) { std::fprintf(stderr, "args: %s richiede valore\n", nm); std::exit(2); }
            return argv[++i];
        };
        if (s == "--surface") a.surface = need("--surface");
        else if (s == "--b") { parse_int_list(need("--b"), a.b_list); a.b_set = true; }
        else if (s == "--pos0") { parse_int_list(need("--pos0"), a.pos0_list); a.pos0_set = true; }
        else if (s == "--u") parse_int_list(need("--u"), a.u_list);
        else if (s == "--blk") a.blk = std::atoi(need("--blk"));
        else if (s == "--maxctx") a.maxctx = std::atoi(need("--maxctx"));
        else if (s == "--splits") { parse_int_list(need("--splits"), a.splits); a.splits_set = true; }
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
        else if (s == "--tol-ab-abs") a.tol_ab_abs = std::atof(need("--tol-ab-abs"));
        else if (s == "--tol-ab-rel") a.tol_ab_rel = std::atof(need("--tol-ab-rel"));
        else if (s == "-h" || s == "--help") { usage(); std::exit(0); }
        else { std::fprintf(stderr, "lab-qsa: argomento sconosciuto %s\n", s.c_str()); usage(); return false; }
    }
    return true;
}

// ---------------------------------------------------------------------------
// Helper numerici host (nomi prefissati: nessuna collisione con l'anonimo di
// qsa.cu). fp8 e4m3 -> f32 ESATTO (e4m3 ⊂ f16 ⊂ f32).
// ---------------------------------------------------------------------------
float lab_fp8_to_f32(uint8_t byte) {
    const int s = byte >> 7, e = (byte >> 3) & 0xF, m = byte & 7;
    if (e == 0) return s ? -(float)m * (1.0f / 512.0f) : (float)m * (1.0f / 512.0f);
    if (e == 15 && m == 7) return NAN; // NaN: il fill non lo produce
    const float v = std::ldexp(1.0f + (float)m / 8.0f, e - 7);
    return s ? -v : v;
}
inline float lab_hround(float x) { return __half2float(__float2half_rn(x)); }
inline float lab_sigf(float x) { return 1.0f / (1.0f + expf(-x)); }

// Top-1: argmax (segndato, primo indice in caso di parita') per ogni
// riga×head su 256 dim; restituisce accordi ref-vs-cand e il totale.
void top1_agree(const __nv_bfloat16* ref, const __nv_bfloat16* cand, int rows,
                int heads, int& agree, int& total) {
    agree = total = 0;
    for (int r = 0; r < rows; ++r) {
        for (int h = 0; h < heads; ++h) {
            const __nv_bfloat16* ra = ref + ((size_t)r * heads + h) * 256;
            const __nv_bfloat16* rc = cand + ((size_t)r * heads + h) * 256;
            int ia = 0, ic = 0;
            float va = -1e30f, vc = -1e30f;
            for (int d = 0; d < 256; ++d) {
                const float fa = (float)ra[d], fc = (float)rc[d];
                if (fa > va) { va = fa; ia = d; }
                if (fc > vc) { vc = fc; ic = d; }
            }
            agree += (ia == ic);
            ++total;
        }
    }
}

// ---------------------------------------------------------------------------
// Reference host — superficie t1 (semantica qsa_attn_t1_2w_body):
//   n_attend = sparse ? kIdxBudget + tail_len : pos0+1
//   kv_pos: dense -> i; sparse i<2048 -> (topk[i>>2]<<2)+(i&3); tail -> ...
//   Q = half(q_bf16 × 0.0625) clamp ±65000; K/V = f16(fp8) Esatti
//   s = (Σ q·k) × ks   (ks sul punteggio, f32)
//   p = exp(s−m); l += p (f32); pv = half(p × vs); acc += pv × v
//   out = (acc/l) × sigmoid(gate_bf16)
// Softmax a due pass (max poi esp/sum): equivalente al merge online dei
// split in f32 — le differenze di arrotondamento restano in tolleranza.
// ---------------------------------------------------------------------------
void ref_t1(const __nv_bfloat16* qg, const std::vector<uint8_t>& k8,
            const std::vector<uint8_t>& v8, const std::vector<float>& ks,
            const std::vector<float>& vs, const std::vector<int32_t>& topk,
            int pos0, int B, __nv_bfloat16* out) {
    const int total_causal = pos0 + 1;
    const int n_comp_groups = total_causal >> 2;
    const bool is_sparse = (n_comp_groups > kIdxTopBlocks);
    const int tail_start = n_comp_groups << 2;
    const int tail_len = total_causal - tail_start;
    const int n_attend = is_sparse ? (kIdxBudget + tail_len) : total_causal;
    std::vector<int> kvp(n_attend);
    std::vector<float> sc(n_attend), kd((size_t)n_attend * 256), vd((size_t)n_attend * 256);
    for (int b = 0; b < B; ++b) {
        // Sequenza kv_pos (indipendente dall'head): dense -> i; sparse
        // i<2048 -> (topk[b][i>>2]<<2)+(i&3); tail -> tail_start+(i-2048).
        auto kvpos = [&](int i) {
            if (!is_sparse) return i;
            if (i < kIdxBudget)
                return (topk[(size_t)b * kIdxTopBlocks + (i >> 2)] << 2) + (i & 3);
            return tail_start + (i - kIdxBudget);
        };
        for (int i = 0; i < n_attend; ++i) kvp[i] = kvpos(i);
        const __nv_bfloat16* qg_b = qg + (size_t)b * kQsaQGateDim;
        __nv_bfloat16* ob = out + (size_t)b * kQsaQHeads * 256;
        for (int kvh = 0; kvh < kQsaKVHeads; ++kvh) {
            // Decodifica K/V una volta per (slot, kvh): f16(fp8) Esatti,
            // LE SCALE NON si applicano a K/V (ks sul punteggio, vs su p).
            for (int i = 0; i < n_attend; ++i) {
                const size_t row_off = ((size_t)kvp[i] * kQsaKVHeads + kvh) * 256;
                for (int d = 0; d < 256; ++d) {
                    kd[(size_t)i * 256 + d] = lab_fp8_to_f32(k8[row_off + d]);
                    vd[(size_t)i * 256 + d] = lab_fp8_to_f32(v8[row_off + d]);
                }
            }
            for (int q = 0; q < 8; ++q) {
                const int h = kvh * 8 + q;
                float qh[256];
                for (int d = 0; d < 256; ++d) {
                    float x = (float)qg_b[h * 512 + d] * 0.0625f;
                    qh[d] = lab_hround(std::min(65000.0f, std::max(-65000.0f, x)));
                }
                float m = -1e30f;
                for (int i = 0; i < n_attend; ++i) {
                    float s = 0.0f;
                    const float* krow = &kd[(size_t)i * 256];
                    for (int d = 0; d < 256; ++d) s += qh[d] * krow[d];
                    s *= ks[(size_t)kvp[i] * kQsaKVHeads + kvh];
                    sc[i] = s;
                    m = std::max(m, s);
                }
                float l = 0.0f;
                std::vector<float> acc(256, 0.0f);
                for (int i = 0; i < n_attend; ++i) {
                    const float p = (sc[i] <= -1e29f) ? 0.0f : expf(sc[i] - m);
                    l += p;
                    if (p == 0.0f) continue;
                    const float pv = lab_hround(p * vs[(size_t)kvp[i] * kQsaKVHeads + kvh]);
                    const float* vrow = &vd[(size_t)i * 256];
                    for (int d = 0; d < 256; ++d) acc[d] += pv * vrow[d];
                }
                const float il = (l > 0.0f) ? 1.0f / l : 0.0f;
                for (int d = 0; d < 256; ++d) {
                    const float gate = lab_sigf((float)qg_b[h * 512 + 256 + d]);
                    ob[(size_t)h * 256 + d] = __float2bfloat16_rn(acc[d] * il * gate);
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Reference host — superficie shkv (semantica k_qsa_attn_sharedkv_mma_body):
//   dense (U=0): kv_pos=i, mask bit t >= first_t=max(0,i−pos0) (causale)
//   union (i<4U): kv_pos=(blocks[i>>2]<<2)+(i&3), mask=masks[i>>2] (bit t)
//   tail: kv_pos=base_tail+(i−4U), mask bit t iff kv_pos ∈ [((pos0+t+1)&~3),
//         pos0+t]; base_tail=(pos0+1)&~3, n_tail=pos0+blk−1−base_tail+1
//   n_kv = dense ? pos0+blk : 4U + n_tail
//   Q = half(q×0.0625); K' = half(f16(fp8)×ks), V' = half(f16(fp8)×vs)
//   (scale in HALF al load, come qsa_load_kv16_to_smem); s = Σ q·K'
//   p = exp(s−m); l += p (f32); acc += half(p) × V'
//   out = (acc/l) × sigmoid(gate)
// ---------------------------------------------------------------------------
void ref_shkv(const __nv_bfloat16* qg, const std::vector<uint8_t>& k8,
              const std::vector<uint8_t>& v8, const std::vector<float>& ks,
              const std::vector<float>& vs, const uint8_t* hub, int U, int pos0,
              int blk, int B, __nv_bfloat16* out) {
    const int base_tail = (pos0 + 1) & ~3;
    const int n_tail = (pos0 + blk - 1) - base_tail + 1;
    const int n_kv = (U == 0) ? (pos0 + blk) : ((U << 2) + n_tail);
    std::vector<int> kvp(n_kv);
    std::vector<uint8_t> att(n_kv);
    std::vector<float> sc(n_kv);
    std::vector<float> kd0((size_t)n_kv * 256), vd0(kd0.size());
    std::vector<float> kd1(kd0.size()), vd1(kd0.size());
    for (int b = 0; b < B; ++b) {
        // Union per-slot: blocks int32[8192]@0, masks u8[8192]@16384, cnt@20480.
        const int32_t* ublk = reinterpret_cast<const int32_t*>(hub + (size_t)b * 32768);
        const uint8_t* umsk = hub + (size_t)b * 32768 + 16384;
        for (int i = 0; i < n_kv; ++i) {
            if (U == 0) kvp[i] = i;
            else if (i < (U << 2)) kvp[i] = (ublk[i >> 2] << 2) + (i & 3);
            else kvp[i] = base_tail + (i - (U << 2));
        }
        const __nv_bfloat16* qg_b = qg + (size_t)b * blk * kQsaQGateDim;
        __nv_bfloat16* ob = out + (size_t)b * blk * kQsaQHeads * 256;
        for (int t = 0; t < blk; ++t) {
            // Mask per i (dipende da t): dense -> causale su first_t;
            // union -> bit t di masks[i>>2]; tail -> finestra allineata.
            for (int i = 0; i < n_kv; ++i) {
                if (U == 0) {
                    const int first_t = std::max(0, kvp[i] - pos0);
                    att[i] = (first_t < blk && t >= first_t) ? 1 : 0;
                } else if (i < (U << 2)) {
                    att[i] = ((umsk[i >> 2] >> t) & 1) ? 1 : 0;
                } else {
                    const int p = pos0 + t;
                    att[i] = (kvp[i] >= ((p + 1) & ~3) && kvp[i] <= p) ? 1 : 0;
                }
            }
            // Decodifica K'/V' per (slot t, kvh): scale in HALF al load
            // (come qsa_load_kv16_to_smem), condivisa tra gli 8 head del
            // gruppo kvh.
            for (int kvh = 0; kvh < kQsaKVHeads; ++kvh) {
                float* kd = (kvh == 0) ? kd0.data() : kd1.data();
                float* vd = (kvh == 0) ? vd0.data() : vd1.data();
                for (int i = 0; i < n_kv; ++i) {
                    if (!att[i]) continue;
                    const size_t row_off = ((size_t)kvp[i] * kQsaKVHeads + kvh) * 256;
                    const float ksx = ks[(size_t)kvp[i] * kQsaKVHeads + kvh];
                    const float vsx = vs[(size_t)kvp[i] * kQsaKVHeads + kvh];
                    for (int d = 0; d < 256; ++d) {
                        kd[(size_t)i * 256 + d] = lab_hround(lab_fp8_to_f32(k8[row_off + d]) * ksx);
                        vd[(size_t)i * 256 + d] = lab_hround(lab_fp8_to_f32(v8[row_off + d]) * vsx);
                    }
                }
            }
            for (int h = 0; h < kQsaQHeads; ++h) {
                const int kvh = h / 8;
                const float* kd = (kvh == 0) ? kd0.data() : kd1.data();
                const float* vd = (kvh == 0) ? vd0.data() : vd1.data();
                float qh[256];
                for (int d = 0; d < 256; ++d) {
                    float x = (float)qg_b[((size_t)t * kQsaQHeads + h) * 512 + d] * 0.0625f;
                    qh[d] = lab_hround(std::min(65000.0f, std::max(-65000.0f, x)));
                }
                float m = -1e30f;
                for (int i = 0; i < n_kv; ++i) {
                    if (!att[i]) { sc[i] = -1e30f; continue; }
                    float s = 0.0f;
                    const float* krow = &kd[(size_t)i * 256];
                    for (int d = 0; d < 256; ++d) s += qh[d] * krow[d];
                    sc[i] = s;
                    m = std::max(m, s);
                }
                float l = 0.0f;
                std::vector<float> acc(256, 0.0f);
                for (int i = 0; i < n_kv; ++i) {
                    if (sc[i] <= -1e29f) continue;
                    const float p = expf(sc[i] - m);
                    l += p;
                    if (p == 0.0f) continue;
                    const float ph = lab_hround(p); // NO vs: già in V'
                    const float* vrow = &vd[(size_t)i * 256];
                    for (int d = 0; d < 256; ++d) acc[d] += ph * vrow[d];
                }
                const float il = (l > 0.0f) ? 1.0f / l : 0.0f;
                for (int d = 0; d < 256; ++d) {
                    const float gate = lab_sigf((float)qg_b[((size_t)t * kQsaQHeads + h) * 512 + 256 + d]);
                    ob[((size_t)t * kQsaQHeads + h) * 256 + d] =
                        __float2bfloat16_rn(acc[d] * il * gate);
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Lanci diretti (bypass whitelist). kAttnSmem identico al TU originale:
// (8*8*264 + 32*264 + 256*34 + 8*8*34) * sizeof(half) = 72448 B.
// ---------------------------------------------------------------------------
constexpr size_t kAttnSmemLab =
    (size_t)(8 * 8 * 264 + 32 * 264 + 256 * 34 + 8 * 8 * 34) * sizeof(__half);

template <int S>
void launch_one(Surf surf, const __nv_bfloat16* qg, const BatchStepMeta* dmeta,
                const int32_t* topk, const uint8_t* ub, float* so, float* sml,
                __nv_bfloat16* out, int B, int blk, cudaStream_t st) {
    if (surf == SURF_T1) {
        k_qsa_attn_t1_2w_split1_batch<S>
            <<<dim3(S, kQsaKVHeads, B), 128, 0, st>>>(qg, dmeta, 0, topk, so, sml);
        k_qsa_attn_split2<S><<<B * kQsaQHeads, 256, 0, st>>>(qg, so, sml, out);
    } else if (surf == SURF_SHKV) {
        static bool attr_done = false;
        if (!attr_done) {
            LAB_CHECK(cudaFuncSetAttribute(k_qsa_attn_sharedkv_mma_split1_batch<S>,
                                           cudaFuncAttributeMaxDynamicSharedMemorySize,
                                           kAttnSmemLab));
            attr_done = true;
        }
        k_qsa_attn_sharedkv_mma_split1_batch<S>
            <<<dim3(S, kQsaKVHeads, B), 256, kAttnSmemLab, st>>>(
                qg, dmeta, 0, ub, so, sml, out, blk);
        if constexpr (S > 1)
            k_qsa_attn_split2<S><<<B * blk * kQsaQHeads, 256, 0, st>>>(qg, so, sml, out);
    } else {
        static bool attr_done = false;
        if (!attr_done) {
            LAB_CHECK(cudaFuncSetAttribute(k_qsa_attn_tree_split1_batch<S>,
                                           cudaFuncAttributeMaxDynamicSharedMemorySize,
                                           kAttnSmemLab));
            attr_done = true;
        }
        const int nqblk = (blk + 7) / 8;
        k_qsa_attn_tree_split1_batch<S>
            <<<dim3(S, kQsaKVHeads * nqblk, B), 256, kAttnSmemLab, st>>>(
                qg, dmeta, 0, ub, so, sml, out, blk);
        if constexpr (S > 1)
            k_qsa_attn_split2<S><<<B * blk * kQsaQHeads, 256, 0, st>>>(qg, so, sml, out);
    }
}

void launch_dispatch(int S, Surf surf, const __nv_bfloat16* qg,
                     const BatchStepMeta* dmeta, const int32_t* topk,
                     const uint8_t* ub, float* so, float* sml,
                     __nv_bfloat16* out, int B, int blk, cudaStream_t st) {
    switch (S) {
        case 1:  launch_one<1>(surf, qg, dmeta, topk, ub, so, sml, out, B, blk, st); break;
        case 7:  launch_one<7>(surf, qg, dmeta, topk, ub, so, sml, out, B, blk, st); break;
        case 10: launch_one<10>(surf, qg, dmeta, topk, ub, so, sml, out, B, blk, st); break;
        case 14: launch_one<14>(surf, qg, dmeta, topk, ub, so, sml, out, B, blk, st); break;
        case 20: launch_one<20>(surf, qg, dmeta, topk, ub, so, sml, out, B, blk, st); break;
        case 28: launch_one<28>(surf, qg, dmeta, topk, ub, so, sml, out, B, blk, st); break;
        default:
            std::fprintf(stderr,
                         "lab-qsa: split %d non istanziato (supportati 1,7,10,14,20,28)\n", S);
            std::exit(2);
    }
}

} // namespace

int main(int argc, char** argv) {
    Args a;
    if (!parse_args(argc, argv, a)) return 2;

    Surf surf;
    if (a.surface == "t1") surf = SURF_T1;
    else if (a.surface == "shkv") surf = SURF_SHKV;
    else if (a.surface == "tree") surf = SURF_TREE;
    else { std::fprintf(stderr, "lab-qsa: --surface t1|shkv|tree (got %s)\n", a.surface.c_str()); return 2; }

    // Validazione + default per surface.
    if (a.b_list.empty()) { std::fprintf(stderr, "--b vuoto\n"); return 2; }
    for (int b : a.b_list) if (b < 1 || b > kMaxSlots) { std::fprintf(stderr, "--b fuori range 1..%d\n", kMaxSlots); return 2; }
    if (surf != SURF_T1) {
        if (a.blk < 1 || a.blk > (surf == SURF_SHKV ? 8 : kMaxTreeNodes)) {
            std::fprintf(stderr, "--blk fuori range 1..%d per surface %s\n",
                         surf == SURF_SHKV ? 8 : kMaxTreeNodes, a.surface.c_str());
            return 2;
        }
        if (a.b_list[0] * a.blk > kMaxVerifyToks) {
            std::fprintf(stderr, "tree/shkv: B*blk=%d > kMaxVerifyToks=%d\n", a.b_list[0] * a.blk, kMaxVerifyToks);
            return 2;
        }
    }
    for (int p : a.pos0_list) if (p < 0) { std::fprintf(stderr, "--pos0 negativo\n"); return 2; }
    const int pos0_max = *std::max_element(a.pos0_list.begin(), a.pos0_list.end());
    // shkv/tree: pos0 effettivo = --pos0[0] se dato, altrimenti 2047 (canonico).
    const int eff_pos0 = (surf == SURF_T1) ? pos0_max : (a.pos0_set ? a.pos0_list[0] : 2047);
    const int need_ctx = eff_pos0 + (surf == SURF_T1 ? 1 : a.blk) + 4;
    if (a.maxctx < need_ctx) { std::fprintf(stderr, "--maxctx %d < necessario %d\n", a.maxctx, need_ctx); return 2; }
    for (int u : a.u_list) {
        if (u < 0 || u > (surf == SURF_TREE ? 8192 : 4096)) {
            std::fprintf(stderr, "--u %d fuori range 0..%d\n", u, surf == SURF_TREE ? 8192 : 4096);
            return 2;
        }
    }
    if (!a.splits_set) {
        if (surf == SURF_T1) a.splits = {1, 7, 10, 14, 20, 28};
        else if (surf == SURF_SHKV) a.splits = {1, 7, 10, 14, 20};
        else a.splits = {1, 7, 10, 14};
    }
    for (int s : a.splits) if (s < 1 || s > 64) { std::fprintf(stderr, "split %d fuori range 1..64\n", s); return 2; }
    if (surf == SURF_T1 && (a.pos0_list.empty())) { std::fprintf(stderr, "--pos0 vuoto\n"); return 2; }

    std::printf("== 20-SM Lab :: family=qsa (QSA split-KV %s) ==\n", a.surface.c_str());
    lab::DeviceInfo dev;
    dev.query();
    dev.print();

    lab::MemGate g = lab::mem_gate(4096, 2048, 1.0);
    std::printf("mem-gate: %s (MemAvailable=%ld MiB SwapFree=%ld MiB cudaFree=%.2f GiB)\n",
                g.ok ? "OK" : "FAIL", g.mem_available_mb, g.swap_free_mb, g.cuda_free_gib);
    if (!g.ok && !a.force) {
        std::printf("gate: %s — run rinviato (usa --force per ignorare)\n", g.reason.c_str());
        return 3;
    }

    // Config list.
    struct Cfg { int B, blk, pos0, U; std::string str; };
    std::vector<Cfg> cfgs;
    if (surf == SURF_T1) {
        for (int b : a.b_list)
            for (int p : a.pos0_list)
                cfgs.push_back({b, 1, p, 0,
                                "surf=t1|B=" + std::to_string(b) + "|pos0=" + std::to_string(p)});
    } else {
        const int Bv = a.b_set ? a.b_list[0] : 8; // verify: B=8 canonico
        for (int u : a.u_list)
            cfgs.push_back({Bv, a.blk, eff_pos0, u,
                            "surf=" + a.surface + "|B=" + std::to_string(Bv) +
                            "|blk=" + std::to_string(a.blk) +
                            "|pos0=" + std::to_string(eff_pos0) +
                            "|U=" + std::to_string(u)});
    }
    const int Smax = *std::max_element(a.splits.begin(), a.splits.end());
    int maxB = 0;
    for (auto& c : cfgs) maxB = std::max(maxB, c.B);
    const int rows_alloc = (surf == SURF_T1) ? maxB : maxB * a.blk;

    std::printf("gpu-warmup: 400 ms burn a banda...\n");
    lab::gpu_warmup(400);

    // Budget + coerenza workspace engine (engine.cu: ws_qsa_split_o_ =
    // kMaxSlots*kDfBlock*kQsaQHeads*kQsaSplits(14)*kQsaHeadDim*4).
    const size_t ws_engine = (size_t)kMaxSlots * kDfBlock * kQsaQHeads * kQsaSplits * kQsaHeadDim * 4;
    const size_t cache_n = (size_t)a.maxctx * kQsaKVHeads * kQsaHeadDim; // per K e V
    const size_t qg_n = (size_t)rows_alloc * kQsaQGateDim;
    const size_t split_o_n = (size_t)rows_alloc * kQsaQHeads * Smax * kQsaHeadDim;
    const size_t split_ml_n = (size_t)rows_alloc * kQsaQHeads * Smax * 2;
    std::printf("budget: qg=%.2f MiB cache(K+V fp8)=%.2f MiB split_o=%.2f MiB (rows=%d Smax=%d)\n",
                qg_n * 2 / 1048576.0, cache_n * 2 / 1048576.0, split_o_n * 4 / 1048576.0,
                rows_alloc, Smax);
    std::printf("engine ws split_o = %.2f MiB (kQsaSplits=%d): ", ws_engine / 1048576.0, kQsaSplits);
    for (int s : a.splits) {
        const size_t need = (size_t)rows_alloc * kQsaQHeads * s * kQsaHeadDim * 4;
        std::printf("S=%d:%s ", s, need <= ws_engine ? "FIT" : "RESIZE");
    }
    std::printf("\n");

    // Buffer device.
    __nv_bfloat16 *qg_dev = nullptr, *out_dev = nullptr;
    uint8_t *k8_dev = nullptr, *v8_dev = nullptr;
    __half *ks_dev = nullptr, *vs_dev = nullptr;
    int32_t* topk_dev = nullptr;
    uint8_t* ub_dev = nullptr; // shkv: B*32768 | tree: B*65536
    uint8_t* tk8_dev = nullptr, *tv8_dev = nullptr; // qsa_tree_kv (B*blk <= 64)
    __half* tks_dev = nullptr, *tvs_dev = nullptr;
    float *so_dev = nullptr, *sml_dev = nullptr;
    BatchStepMeta* dmeta = nullptr;
    LAB_CHECK(cudaMalloc(&qg_dev, qg_n * 2));
    LAB_CHECK(cudaMalloc(&out_dev, (size_t)rows_alloc * kQsaQHeads * 256 * 2));
    LAB_CHECK(cudaMalloc(&k8_dev, cache_n));
    LAB_CHECK(cudaMalloc(&v8_dev, cache_n));
    LAB_CHECK(cudaMalloc(&ks_dev, (size_t)a.maxctx * kQsaKVHeads * sizeof(__half)));
    LAB_CHECK(cudaMalloc(&vs_dev, (size_t)a.maxctx * kQsaKVHeads * sizeof(__half)));
    LAB_CHECK(cudaMalloc(&topk_dev, (size_t)maxB * kIdxTopBlocks * sizeof(int32_t)));
    LAB_CHECK(cudaMalloc(&ub_dev, (size_t)maxB * (surf == SURF_TREE ? 65536 : 32768)));
    LAB_CHECK(cudaMalloc(&tk8_dev, (size_t)kMaxVerifyToks * kQsaKVHeads * kQsaHeadDim));
    LAB_CHECK(cudaMalloc(&tv8_dev, (size_t)kMaxVerifyToks * kQsaKVHeads * kQsaHeadDim));
    LAB_CHECK(cudaMalloc(&tks_dev, (size_t)kMaxVerifyToks * kQsaKVHeads * sizeof(__half)));
    LAB_CHECK(cudaMalloc(&tvs_dev, (size_t)kMaxVerifyToks * kQsaKVHeads * sizeof(__half)));
    LAB_CHECK(cudaMalloc(&so_dev, split_o_n * 4));
    LAB_CHECK(cudaMalloc(&sml_dev, split_ml_n * 4));
    LAB_CHECK(cudaMalloc(&dmeta, sizeof(BatchStepMeta)));

    // Riempimenti deterministici (seed fisso). qg/cache/tkv: una volta.
    std::vector<__nv_bfloat16> hqg(qg_n);
    lab::fill_bf16(hqg.data(), qg_n, a.seed + 11, 1.0f, true);
    LAB_CHECK(cudaMemcpy(qg_dev, hqg.data(), qg_n * 2, cudaMemcpyHostToDevice));

    std::vector<uint8_t> hk8(cache_n), hv8(cache_n);
    std::vector<float> hks((size_t)a.maxctx * kQsaKVHeads), hvs(hks.size());
    {
        std::mt19937 gc(a.seed + 12);
        for (size_t i = 0; i < cache_n; ++i) {
            const uint32_t r = gc();
            const int e = 1 + (int)(r % 14);       // 1..14: mai NaN e4m3
            const int m = (int)((r >> 4) % 8);
            const int s = (int)((r >> 7) & 1);
            hk8[i] = (uint8_t)((s << 7) | (e << 3) | m);
            const uint32_t r2 = gc();
            hv8[i] = (uint8_t)((((r2 >> 1) & 1) << 7) | ((1 + (int)(r2 % 14)) << 3) | (int)((r2 >> 5) % 8));
        }
        for (size_t i = 0; i < hks.size(); ++i) {
            const float x = 0.5f + (float)(gc() % 1000) / 1000.0f; // [0.5,1.5)
            hks[i] = lab_hround(x);
            hvs[i] = lab_hround(0.5f + (float)(gc() % 1000) / 1000.0f);
        }
    }
    LAB_CHECK(cudaMemcpy(k8_dev, hk8.data(), cache_n, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(v8_dev, hv8.data(), cache_n, cudaMemcpyHostToDevice));
    std::vector<__half> hks_h(hks.size()), hvs_h(hvs.size());
    for (size_t i = 0; i < hks.size(); ++i) {
        hks_h[i] = __float2half(hks[i]);
        hvs_h[i] = __float2half(hvs[i]);
    }
    LAB_CHECK(cudaMemcpy(ks_dev, hks_h.data(), hks.size() * sizeof(__half), cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(vs_dev, hvs_h.data(), hvs.size() * sizeof(__half), cudaMemcpyHostToDevice));

    // qsa_tree_kv (superficie tree): stesso pattern fp8, 64 token.
    const size_t tkv_n = (size_t)kMaxVerifyToks * kQsaKVHeads * kQsaHeadDim;
    std::vector<uint8_t> htk8(tkv_n), htv8(tkv_n);
    std::vector<__half> htks((size_t)kMaxVerifyToks * kQsaKVHeads), htvs(htks.size());
    {
        std::mt19937 gt(a.seed + 13);
        for (size_t i = 0; i < htk8.size(); ++i) {
            const uint32_t r = gt();
            htk8[i] = (uint8_t)((((r >> 7) & 1) << 7) | ((1 + (int)(r % 14)) << 3) | (int)((r >> 4) % 8));
            const uint32_t r2 = gt();
            htv8[i] = (uint8_t)((((r2 >> 1) & 1) << 7) | ((1 + (int)(r2 % 14)) << 3) | (int)((r2 >> 5) % 8));
        }
        for (size_t i = 0; i < htks.size(); ++i) {
            htks[i] = __float2half(lab_hround(0.5f + (float)(gt() % 1000) / 1000.0f));
            htvs[i] = __float2half(lab_hround(0.5f + (float)(gt() % 1000) / 1000.0f));
        }
    }
    LAB_CHECK(cudaMemcpy(tk8_dev, htk8.data(), htk8.size(), cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(tv8_dev, htv8.data(), htv8.size(), cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(tks_dev, htks.data(), htks.size() * sizeof(__half), cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(tvs_dev, htvs.data(), htvs.size() * sizeof(__half), cudaMemcpyHostToDevice));

    cudaStream_t stream = 0;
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
            csv.row({"qsa", cfg, variant, "rep", std::to_string(i),
                     std::to_string(st.samples_ms[i]), "", "", "", "", "", "", "", "", ""});
        csv.row({"qsa", cfg, variant, "stats", "", "",
                 std::to_string(st.median), std::to_string(st.mean),
                 std::to_string(st.stddev), std::to_string(st.cv),
                 std::to_string(st.min_ms), std::to_string(st.max_ms),
                 std::to_string(st.reps_valid), std::to_string(st.reps_total),
                 st.contaminated ? "1" : "0"});
    };
    auto csv_cmp = [&](const std::string& cfg, const std::string& kind,
                       const lab::CmpResult& c) {
        if (!csv.opened) return;
        csv.row({"qsa", cfg, kind, "stats", "", "", "", "", "", "",
                 std::to_string(c.max_abs), std::to_string(c.max_rel),
                 std::to_string(c.n_diff), "", c.pass ? "0" : "1"});
    };
    auto csv_top1 = [&](const std::string& cfg, const std::string& kind,
                        int agree, int total) {
        if (!csv.opened) return;
        csv.row({"qsa", cfg, kind, "top1", "", "", "", "", "", "",
                 std::to_string(agree), std::to_string(total), "", "", ""});
    };

    if (a.occupancy) {
        lab::print_occupancy("t1_2w<7>", k_qsa_attn_t1_2w_split1_batch<7>, 128, 0);
        lab::print_occupancy("t1_2w<28>", k_qsa_attn_t1_2w_split1_batch<28>, 128, 0);
        lab::print_occupancy("shkv<7>", k_qsa_attn_sharedkv_mma_split1_batch<7>, 256, kAttnSmemLab);
        lab::print_occupancy("shkv<14>", k_qsa_attn_sharedkv_mma_split1_batch<14>, 256, kAttnSmemLab);
        lab::print_occupancy("tree<7>", k_qsa_attn_tree_split1_batch<7>, 256, kAttnSmemLab);
        lab::print_occupancy("tree<14>", k_qsa_attn_tree_split1_batch<14>, 256, kAttnSmemLab);
        lab::print_occupancy("split2<7>", k_qsa_attn_split2<7>, 256, 0);
        lab::print_occupancy("split2<28>", k_qsa_attn_split2<28>, 256, 0);
    }

    // Host fill per-config (union/topk/meta) + reference.
    std::vector<__nv_bfloat16> out_host((size_t)rows_alloc * kQsaQHeads * 256);
    std::vector<int32_t> htopk((size_t)maxB * kIdxTopBlocks);
    std::vector<uint8_t> hub((size_t)maxB * (surf == SURF_TREE ? 65536 : 32768));
    std::vector<BatchStepMeta> hmeta(1);
    std::vector<__nv_bfloat16> ref_out;

    auto fill_meta = [&](const Cfg& c) {
        std::memset(hmeta.data(), 0, sizeof(BatchStepMeta));
        for (int b = 0; b < c.B; ++b) {
            hmeta[0].pos_start[b] = c.pos0;
            QsaLayerCache& cc = hmeta[0].qsa_cache[0][b];
            cc.kv_dtype = KvDType::FP8;
            cc.max_ctx = a.maxctx;
            cc.k_fp8 = k8_dev;
            cc.v_fp8 = v8_dev;
            cc.k_scale = ks_dev;
            cc.v_scale = vs_dev;
            if (surf == SURF_TREE) {
                for (int w = 0; w < kMaxTreeNodes; ++w)
                    hmeta[0].tree_anc_mask[b][w] = 0xFFFF;
                QsaTreeKvBuf& tk = hmeta[0].qsa_tree_kv[0];
                tk.k_fp8 = tk8_dev;
                tk.v_fp8 = tv8_dev;
                tk.k_scale = tks_dev;
                tk.v_scale = tvs_dev;
            }
        }
        LAB_CHECK(cudaMemcpy(dmeta, hmeta.data(), sizeof(BatchStepMeta), cudaMemcpyHostToDevice));
    };

    auto fill_topk = [&](const Cfg& c) {
        if (surf != SURF_T1) return;
        const int ncomp = (c.pos0 + 1) >> 2;
        std::mt19937 gt(a.seed + 14 + (uint32_t)c.pos0);
        for (int b = 0; b < c.B; ++b)
            for (int gg = 0; gg < kIdxTopBlocks; ++gg)
                htopk[(size_t)b * kIdxTopBlocks + gg] = ncomp > 0 ? (int32_t)(gt() % (uint32_t)ncomp) : 0;
        LAB_CHECK(cudaMemcpy(topk_dev, htopk.data(), (size_t)c.B * kIdxTopBlocks * sizeof(int32_t),
                             cudaMemcpyHostToDevice));
    };

    auto fill_union = [&](const Cfg& c) {
        if (surf == SURF_T1) return;
        const int ncomp = (c.pos0 + 1) >> 2;
        std::mt19937 gu(a.seed + 15 + (uint32_t)c.U);
        std::fill(hub.begin(), hub.end(), 0);
        for (int b = 0; b < c.B; ++b) {
            if (surf == SURF_SHKV) {
                uint8_t* ub = hub.data() + (size_t)b * 32768;
                int32_t* blocks = reinterpret_cast<int32_t*>(ub);
                uint8_t* masks = ub + 16384;
                int32_t* cnt = reinterpret_cast<int32_t*>(ub + 20480);
                *cnt = c.U;
                for (int gg = 0; gg < c.U; ++gg) {
                    blocks[gg] = ncomp > 0 ? (int32_t)(gu() % (uint32_t)ncomp) : 0;
                    uint8_t m = 0;
                    for (int t = 0; t < c.blk; ++t)
                        if (gu() % 4 != 0) m |= (uint8_t)(1u << t);
                    masks[gg] = m;
                }
            } else {
                uint8_t* ub = hub.data() + (size_t)b * 65536;
                int32_t* blocks = reinterpret_cast<int32_t*>(ub);
                uint16_t* masks = reinterpret_cast<uint16_t*>(ub + 32768);
                int32_t* cnt = reinterpret_cast<int32_t*>(ub + 49152);
                uint8_t* sel = ub + 49168;
                *cnt = c.U;
                for (int w = 0; w < kMaxTreeNodes; ++w) sel[w] = 0xFF;
                for (int gg = 0; gg < c.U; ++gg) {
                    blocks[gg] = ncomp > 0 ? (int32_t)(gu() % (uint32_t)ncomp) : 0;
                    uint16_t m = 0;
                    for (int t = 0; t < c.blk; ++t)
                        if (gu() % 4 != 0) m |= (uint16_t)(1u << t);
                    masks[gg] = m;
                }
            }
        }
        LAB_CHECK(cudaMemcpy(ub_dev, hub.data(), (size_t)c.B * (surf == SURF_TREE ? 65536 : 32768),
                             cudaMemcpyHostToDevice));
    };

    auto run_and_fetch = [&](const Cfg& c, int S) {
        const int rows = (surf == SURF_T1) ? c.B : c.B * c.blk;
        LAB_CHECK(cudaMemset(out_dev, 0, (size_t)rows * kQsaQHeads * 256 * 2));
        LAB_CHECK(cudaMemset(so_dev, 0, (size_t)rows * kQsaQHeads * S * kQsaHeadDim * 4));
        LAB_CHECK(cudaMemset(sml_dev, 0, (size_t)rows * kQsaQHeads * S * 2 * 4));
        launch_dispatch(S, surf, qg_dev, dmeta, topk_dev, ub_dev, so_dev, sml_dev, out_dev,
                        c.B, c.blk, stream);
        LAB_CHECK(cudaStreamSynchronize(stream));
        LAB_CHECK(cudaMemcpy(out_host.data(), out_dev, (size_t)rows * kQsaQHeads * 256 * 2,
                             cudaMemcpyDeviceToHost));
    };

    auto cmp_report = [&](const Cfg& c, int S, const std::string& kind,
                          const __nv_bfloat16* refv, const __nv_bfloat16* cand,
                          double ta, double tr) {
        const int rows = (surf == SURF_T1) ? c.B : c.B * c.blk;
        const size_t n = (size_t)rows * kQsaQHeads * 256;
        lab::CmpResult cr = lab::compare_bf16(refv, cand, n, ta, tr);
        lab::print_cmp((kind + " S=" + std::to_string(S)).c_str(), cr, ta, tr);
        csv_cmp(c.str + "|S=" + std::to_string(S), kind, cr);
        int agree = 0, total = 0;
        top1_agree(refv, cand, rows, kQsaQHeads, agree, total);
        std::printf("%-28s top1=%d/%d (%.1f%%)\n", (kind + " S=" + std::to_string(S)).c_str(),
                    agree, total, total ? 100.0 * agree / total : 0.0);
        csv_top1(c.str + "|S=" + std::to_string(S), kind, agree, total);
        return cr.pass;
    };

    bool all_pass = true;

    // A/B mode.
    if (a.ab) {
        if (a.ab_pair.size() != 2) { std::fprintf(stderr, "--ab richiede S1,S2\n"); return 2; }
        const int Sa = std::atoi(a.ab_pair[0].c_str()), Sb = std::atoi(a.ab_pair[1].c_str());
        std::printf("\n-- A/B alternato: A=S%d vs B=S%d (reps=%d, warmup=%d) --\n", Sa, Sb,
                    a.reps, a.warmup);
        for (const auto& c : cfgs) {
            fill_meta(c);
            fill_topk(c);
            fill_union(c);
            auto fa = [&](cudaStream_t st) {
                launch_dispatch(Sa, surf, qg_dev, dmeta, topk_dev, ub_dev, so_dev, sml_dev,
                                out_dev, c.B, c.blk, st);
            };
            auto fb = [&](cudaStream_t st) {
                launch_dispatch(Sb, surf, qg_dev, dmeta, topk_dev, ub_dev, so_dev, sml_dev,
                                out_dev, c.B, c.blk, st);
            };
            lab::ABStats ab = lab::ab_bench(("qsa S=" + std::to_string(Sa)).c_str(), fa,
                                            ("qsa S=" + std::to_string(Sb)).c_str(), fb,
                                            a.warmup, a.reps, stream);
            csv_stats(c.str + "|S=" + std::to_string(Sa), "A", ab.a);
            csv_stats(c.str + "|S=" + std::to_string(Sb), "B", ab.b);
            run_and_fetch(c, Sa);
            std::vector<__nv_bfloat16> oa(out_host.begin(), out_host.begin() + (size_t)((surf == SURF_T1 ? c.B : c.B * c.blk) * kQsaQHeads * 256));
            run_and_fetch(c, Sb);
            all_pass &= cmp_report(c, Sa, "ab-vs", oa.data(), out_host.data(),
                                   a.tol_ab_abs, a.tol_ab_rel);
        }
        if (!a.manifest_path.empty())
            lab::write_manifest(a.manifest_path, "qsa-ab", a.sha, a.branch,
                                {{"surface", a.surface},
                                 {"sa", std::to_string(Sa)}, {"sb", std::to_string(Sb)},
                                 {"blk", std::to_string(a.blk)}, {"maxctx", std::to_string(a.maxctx)},
                                 {"seed", std::to_string(a.seed)}, {"reps", std::to_string(a.reps)},
                                 {"warmup", std::to_string(a.warmup)},
                                 {"tol_ab", std::to_string(a.tol_ab_abs) + "/" + std::to_string(a.tol_ab_rel)}});
        return all_pass ? 0 : 1;
    }

    // Mode standard: per config → reference (t1/shkv) + per S: ref-cmp,
    // equivalenza vs baseline (primo della lista), bench.
    for (const auto& c : cfgs) {
        std::printf("\n-- config %s (S in {%s}) --\n", c.str.c_str(),
                    [&] { std::string s; for (int x : a.splits) s += std::to_string(x) + ","; return s; }().c_str());
        fill_meta(c);
        fill_topk(c);
        fill_union(c);
        if (a.do_ref && surf != SURF_TREE) {
            const int rows = (surf == SURF_T1) ? c.B : c.B * c.blk;
            ref_out.assign((size_t)rows * kQsaQHeads * 256, __nv_bfloat16(0.0f));
            if (surf == SURF_T1) {
                ref_t1(hqg.data(), hk8, hv8, hks, hvs, htopk, c.pos0, c.B, ref_out.data());
            } else {
                ref_shkv(hqg.data(), hk8, hv8, hks, hvs, hub.data(), c.U, c.pos0, c.blk, c.B,
                         ref_out.data());
            }
            std::printf("reference host calcolata (%s)\n", c.str.c_str());
            // Il ref host tiene la GPU idle per secondi: il clock cala e il
            // warm-up del bench (~ms) non lo recupera → misura a clock basso
            // (shkv: 2.1x). Re-warm esplicito prima del loop split: il regime
            // caldo e' quello rappresentativo della production (layer QSA
            // back-to-back dentro lo step di verify).
            lab::gpu_warmup(150);
        }
        std::vector<__nv_bfloat16> base_out;
        for (size_t vi = 0; vi < a.splits.size(); ++vi) {
            const int S = a.splits[vi];
            run_and_fetch(c, S);
            if (a.do_ref && surf != SURF_TREE)
                all_pass &= cmp_report(c, S, "ref-cmp", ref_out.data(), out_host.data(),
                                       a.tol_ref_abs, a.tol_ref_rel);
            if (vi == 0) {
                base_out = out_host;
            } else {
                all_pass &= cmp_report(c, S, "base-cmp", base_out.data(), out_host.data(),
                                       a.tol_ab_abs, a.tol_ab_rel);
            }
            auto f = [&](cudaStream_t st) {
                launch_dispatch(S, surf, qg_dev, dmeta, topk_dev, ub_dev, so_dev, sml_dev,
                                out_dev, c.B, c.blk, st);
            };
            lab::BenchStats st = lab::bench(f, a.warmup, a.reps, stream);
            lab::print_stats(("qsa " + c.str + " S=" + std::to_string(S)).c_str(), st);
            csv_stats(c.str + "|S=" + std::to_string(S), std::to_string(S), st);
        }
    }

    if (!a.manifest_path.empty()) {
        std::string cfg_join;
        for (size_t i = 0; i < cfgs.size(); ++i) cfg_join += (i ? ";" : "") + cfgs[i].str;
        std::string sp_join;
        for (int x : a.splits) sp_join += std::to_string(x) + ",";
        lab::write_manifest(a.manifest_path, "qsa", a.sha, a.branch,
                            {{"surface", a.surface}, {"cfgs", cfg_join},
                             {"blk", std::to_string(a.blk)}, {"maxctx", std::to_string(a.maxctx)},
                             {"splits", sp_join}, {"seed", std::to_string(a.seed)},
                             {"reps", std::to_string(a.reps)}, {"warmup", std::to_string(a.warmup)},
                             {"tol_ref", std::to_string(a.tol_ref_abs) + "/" + std::to_string(a.tol_ref_rel)},
                             {"tol_ab", std::to_string(a.tol_ab_abs) + "/" + std::to_string(a.tol_ab_rel)}});
    }

    LAB_CHECK(cudaFree(qg_dev)); LAB_CHECK(cudaFree(out_dev));
    LAB_CHECK(cudaFree(k8_dev)); LAB_CHECK(cudaFree(v8_dev));
    LAB_CHECK(cudaFree(ks_dev)); LAB_CHECK(cudaFree(vs_dev));
    LAB_CHECK(cudaFree(topk_dev)); LAB_CHECK(cudaFree(ub_dev));
    LAB_CHECK(cudaFree(tk8_dev)); LAB_CHECK(cudaFree(tv8_dev));
    LAB_CHECK(cudaFree(tks_dev)); LAB_CHECK(cudaFree(tvs_dev));
    LAB_CHECK(cudaFree(so_dev)); LAB_CHECK(cudaFree(sml_dev));
    LAB_CHECK(cudaFree(dmeta));
    return all_pass ? 0 : 1;
}