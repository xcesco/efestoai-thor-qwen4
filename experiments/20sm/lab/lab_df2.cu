// ============================================================================
// lab_df2.cu — Famiglia DFlash2: Split-KV GQA sliding-window attention (T01
// smoke test + base A/B per T04).
//
// Include il TU originale `kernels/dflash2.cu` (pin v0.14.0 = 5a127b9) e
// lancia DIRETTAMENTE i template k_df_sliding_attn_mma_split1_batch_s<S> +
// k_df_sliding_attn_split2_s<S>, bypassando la whitelist di
// pick_df_batch_splits (il percorso production resta intatto: whitelist
// {1,2,3,4,7,14} + default 7).
//
// Uso:
//   lab-df2 [--splits 7,14] [--b 1] [--blk 8] [--pa 2047] [--layer 2]
//           [--reps 7] [--warmup 2] [--seed 42] [--ab S1,S2]
//           [--csv PATH] [--manifest PATH] [--sha SHA] [--branch NAME]
//           [--no-ref] [--force] [--occupancy]
//           [--tol-ref-abs X --tol-ref-rel Y --tol-ab-abs X --tol-ab-rel Y]
//
// Correctness: reference host fp32 (stessa semantica mask/window del kernel)
// + equivalenza tra varianti S. Timing: CUDA events, warm-up, repliche,
// mediana/dispersione; --ab alterna l'ordine A/B a replica dispari.
// ============================================================================

#include "lab_util.cuh"
#include "dflash2.cu" // TU originale (namespace pico) via -I$(SRC)/kernels

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

using namespace pico;

namespace {

struct Args {
    std::vector<int> splits = {7, 14};
    int B = 1;
    int blk = kDfBlock; // 8
    int pa = kDfWindow - 1; // 2047: finestra piena
    int layer = 2;
    int reps = 7;
    int warmup = 2;
    uint32_t seed = 42;
    bool ab = false;
    std::string csv_path, manifest_path, sha = "unknown", branch = "unknown";
    bool do_ref = true;
    bool force = false;
    bool occupancy = false;
    double tol_ref_abs = 0.05, tol_ref_rel = 0.05;
    double tol_ab_abs = 0.016, tol_ab_rel = 0.01;
    std::vector<std::string> ab_pair;
};

void usage() {
    std::printf(
        "lab-df2 [--splits 7,14] [--b 1] [--blk 8] [--pa 2047] [--layer 2] "
        "[--reps 7] [--warmup 2] [--seed 42] [--ab S1,S2] [--csv PATH] "
        "[--manifest PATH] [--sha SHA] [--branch NAME] [--no-ref] [--force] "
        "[--occupancy] [--tol-ref-abs X --tol-ref-rel Y --tol-ab-abs X "
        "--tol-ab-rel Y]\n");
}

bool parse_args(int argc, char** argv, Args& a) {
    for (int i = 1; i < argc; ++i) {
        std::string s = argv[i];
        auto need = [&](const char* nm) -> const char* {
            if (i + 1 >= argc) { std::fprintf(stderr, "args: %s richiede valore\n", nm); std::exit(2); }
            return argv[++i];
        };
        auto split_ints = [&](const char* v) {
            a.splits.clear();
            std::string t = v; size_t p;
            while ((p = t.find(',')) != std::string::npos) { a.splits.push_back(std::atoi(t.substr(0, p).c_str())); t = t.substr(p + 1); }
            if (!t.empty()) a.splits.push_back(std::atoi(t.c_str()));
        };
        if (s == "--splits") split_ints(need("--splits"));
        else if (s == "--b") a.B = std::atoi(need("--b"));
        else if (s == "--blk") a.blk = std::atoi(need("--blk"));
        else if (s == "--pa") a.pa = std::atoi(need("--pa"));
        else if (s == "--layer") a.layer = std::atoi(need("--layer"));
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
        else { std::fprintf(stderr, "lab-df2: argomento sconosciuto %s\n", s.c_str()); usage(); return false; }
    }
    if (a.B < 1 || a.B > kMaxSlots) { std::fprintf(stderr, "--b fuori range 1..%d\n", kMaxSlots); return false; }
    if (a.blk < 1 || a.blk > kDfBlock) { std::fprintf(stderr, "--blk fuori range 1..%d\n", kDfBlock); return false; }
    if (a.pa < 0) { std::fprintf(stderr, "--pa negativo\n"); return false; }
    if (a.layer < 0 || a.layer >= 5) { std::fprintf(stderr, "--layer 0..4\n"); return false; }
    for (int s : a.splits) if (s < 1 || s > 64) { std::fprintf(stderr, "split %d fuori range 1..64\n", s); return false; }
    return true;
}

// Reference host fp32: stessa semantica mask/window del kernel batch.
// Query j (pos pa+j), head qh: key = righe ctx [base_ctx, pa-1] con
// pos_i >= pa - (kDfWindow-1) + j, più righe block bj <= j.
void df2_reference(const __nv_bfloat16* q_buf, const __nv_bfloat16* k_buf,
                   const __nv_bfloat16* v_buf, const __nv_bfloat16* k_ring,
                   const __nv_bfloat16* v_ring, __nv_bfloat16* out, int B,
                   int blk, int pa, int layer) {
    const int base_ctx = std::max(0, pa - (kDfWindow - 1));
    const int ctx_len = pa - base_ctx;
    const size_t layer_stride = (size_t)kDfRingCap * kDfKVHeads * kDfHeadDim;
    const __nv_bfloat16* kr = k_ring + (size_t)layer * layer_stride;
    const __nv_bfloat16* vr = v_ring + (size_t)layer * layer_stride;
    const float inv = 1.0f / std::sqrt(128.0f);
    std::vector<float> sc(ctx_len + blk);
    for (int b = 0; b < B; ++b) {
        const __nv_bfloat16* qb = q_buf + (size_t)b * blk * kDfQDim;
        const __nv_bfloat16* kb = k_buf + (size_t)b * blk * kDfKVDim;
        const __nv_bfloat16* vb = v_buf + (size_t)b * blk * kDfKVDim;
        __nv_bfloat16* ob = out + (size_t)b * blk * kDfQDim;
        for (int j = 0; j < blk; ++j) {
            for (int qh = 0; qh < kDfQHeads; ++qh) {
                const int kvh = qh / 8;
                const __nv_bfloat16* q = qb + ((size_t)j * kDfQHeads + qh) * 128;
                float m = -1e30f, l = 0.0f;
                // punteggi (due pass: max poi esp/sum come il kernel online)
                for (int i = 0; i < ctx_len + blk; ++i) {
                    const __nv_bfloat16* k;
                    bool attends;
                    if (i < ctx_len) {
                        const int pos_i = base_ctx + i;
                        const int rp = pos_i % kDfRingCap;
                        k = kr + ((size_t)rp * kDfKVHeads + kvh) * 128;
                        attends = (j <= pos_i + (kDfWindow - 1) - pa);
                    } else {
                        const int bj = i - ctx_len;
                        k = kb + ((size_t)bj * kDfKVHeads + kvh) * 128;
                        attends = (j >= bj);
                    }
                    float s = attends ? 0.0f : -1e30f;
                    if (attends) {
                        for (int d = 0; d < 128; ++d)
                            s += (float)q[d] * (float)k[d] * inv;
                    }
                    sc[i] = s;
                    m = std::max(m, s);
                }
                std::vector<float> acc(128, 0.0f);
                for (int i = 0; i < ctx_len + blk; ++i) {
                    const float p = (sc[i] <= -1e29f) ? 0.0f : std::exp(sc[i] - m);
                    l += p;
                    if (p == 0.0f) continue;
                    const __nv_bfloat16* v;
                    if (i < ctx_len) {
                        const int rp = (base_ctx + i) % kDfRingCap;
                        v = vr + ((size_t)rp * kDfKVHeads + kvh) * 128;
                    } else {
                        v = vb + ((size_t)(i - ctx_len) * kDfKVHeads + kvh) * 128;
                    }
                    for (int d = 0; d < 128; ++d) acc[d] += p * (float)v[d];
                }
                const float il = (l > 0.0f) ? 1.0f / l : 0.0f;
                __nv_bfloat16* o = ob + ((size_t)j * kDfQHeads + qh) * 128;
                for (int d = 0; d < 128; ++d) o[d] = __float2bfloat16_rn(acc[d] * il);
            }
        }
    }
}

template <int S>
void launch_one(const __nv_bfloat16* q, const __nv_bfloat16* k, const __nv_bfloat16* v,
                const BatchStepMeta* dmeta, int layer, float* split_o, float* split_ml,
                __nv_bfloat16* out, int B, int blk, cudaStream_t stream) {
    k_df_sliding_attn_mma_split1_batch_s<S>
        <<<dim3(S, kDfKVHeads, B), 256, 0, stream>>>(q, k, v, dmeta, layer, split_o,
                                                     split_ml, out, blk);
    if constexpr (S > 1) {
        k_df_sliding_attn_split2_s<S>
            <<<B * blk * kDfQHeads, 128, 0, stream>>>(split_o, split_ml, out);
    }
}

void launch_dispatch(int S, const __nv_bfloat16* q, const __nv_bfloat16* k,
                     const __nv_bfloat16* v, const BatchStepMeta* dmeta, int layer,
                     float* split_o, float* split_ml, __nv_bfloat16* out, int B,
                     int blk, cudaStream_t stream) {
    switch (S) {
        case 1: launch_one<1>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 2: launch_one<2>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 3: launch_one<3>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 4: launch_one<4>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 5: launch_one<5>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 7: launch_one<7>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 10: launch_one<10>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 14: launch_one<14>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 16: launch_one<16>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 20: launch_one<20>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        case 28: launch_one<28>(q, k, v, dmeta, layer, split_o, split_ml, out, B, blk, stream); break;
        default:
            std::fprintf(stderr, "lab-df2: split %d non istanziato (supportati 1..5,7,10,14,16,20,28)\n", S);
            std::exit(2);
    }
}

} // namespace

int main(int argc, char** argv) {
    Args a;
    if (!parse_args(argc, argv, a)) return 2;

    std::printf("== 20-SM Lab :: family=df2 (DFlash2 split-KV sliding attention) ==\n");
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

    const int B = a.B, blk = a.blk;
    const int Smax = *std::max_element(a.splits.begin(), a.splits.end());

    // Burn per ramp-up clock (misure fredde = sistematicamente lente)
    std::printf("gpu-warmup: 400 ms burn a banda...\n");
    lab::gpu_warmup(400);

    // Buffer (budget conservativo: ring 5 strati condivisi + q/k/v + split)
    const size_t ring_n = (size_t)5 * kDfRingCap * kDfKVHeads * kDfHeadDim; // per K e V
    const size_t qkv_n = (size_t)B * blk * kDfQDim;
    const size_t kv_n = (size_t)B * blk * kDfKVDim;
    const size_t split_n = (size_t)B * blk * kDfQHeads * Smax * kDfHeadDim;
    std::printf("budget: ring=%.2f MiB q=%.2f MiB kv=%.2f MiB split_o=%.2f MiB (Smax=%d)\n",
                ring_n * 2 * 2 / 1048576.0, qkv_n * 2 / 1048576.0, kv_n * 2 / 1048576.0,
                split_n * 4 / 1048576.0, Smax);

    __nv_bfloat16 *k_ring, *v_ring, *q_buf, *k_buf, *v_buf, *attn_out;
    float *split_o, *split_ml;
    LAB_CHECK(cudaMalloc(&k_ring, ring_n * 2));
    LAB_CHECK(cudaMalloc(&v_ring, ring_n * 2));
    LAB_CHECK(cudaMalloc(&q_buf, qkv_n * 2));
    LAB_CHECK(cudaMalloc(&k_buf, kv_n * 2));
    LAB_CHECK(cudaMalloc(&v_buf, kv_n * 2));
    LAB_CHECK(cudaMalloc(&attn_out, qkv_n * 2));
    LAB_CHECK(cudaMalloc(&split_o, split_n * 4));
    LAB_CHECK(cudaMalloc(&split_ml, (size_t)B * blk * kDfQHeads * Smax * 2 * 4));

    // Riempimento deterministico (seed fisso): un pattern per strato, replicato
    // su tutti e 5 i layer (device e reference vedono gli stessi dati).
    const size_t layer_n = (size_t)kDfRingCap * kDfKVHeads * kDfHeadDim;
    std::vector<__nv_bfloat16> h_layer(layer_n);
    lab::fill_bf16_indexed(h_layer.data(), kDfRingCap, kDfKVHeads * kDfHeadDim, a.seed);
    std::vector<__nv_bfloat16> h_ring(ring_n);
    for (int l = 0; l < 5; ++l)
        std::copy(h_layer.begin(), h_layer.end(), h_ring.begin() + (size_t)l * layer_n);
    const size_t layer_bytes = layer_n * 2;
    for (int l = 0; l < 5; ++l) {
        LAB_CHECK(cudaMemcpy(k_ring + (size_t)l * layer_n, h_ring.data() + (size_t)l * layer_n,
                             layer_bytes, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(v_ring + (size_t)l * layer_n, h_ring.data() + (size_t)l * layer_n,
                             layer_bytes, cudaMemcpyHostToDevice));
    }
    std::vector<__nv_bfloat16> hq(qkv_n), hk(kv_n), hv(kv_n);
    lab::fill_bf16(hq.data(), qkv_n, a.seed + 1, 1.0f, true);
    lab::fill_bf16(hk.data(), kv_n, a.seed + 2, 1.0f, true);
    lab::fill_bf16(hv.data(), kv_n, a.seed + 3, 1.0f, true);
    LAB_CHECK(cudaMemcpy(q_buf, hq.data(), qkv_n * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(k_buf, hk.data(), kv_n * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(v_buf, hv.data(), kv_n * 2, cudaMemcpyHostToDevice));

    // BatchStepMeta device: UN solo struct (il kernel indicizza gli array
    // per-slot pos_start[b]/df_ring[b] dentro di essa) — BUG T04: prima si
    // scriveva hmeta[b].campo[b] su B struct e solo hmeta[0] arrivava su
    // device → slot b>0 con pa=0 e ring null (ref-cmp FAIL a B>=2, timing
    // sottostimato). Ora hmeta[0] viene ripieno per tutti gli slot.
    std::vector<BatchStepMeta> hmeta(1);
    std::memset(hmeta.data(), 0, sizeof(BatchStepMeta));
    for (int b = 0; b < B; ++b) {
        hmeta[0].pos_start[b] = a.pa;
        hmeta[0].df_ring[b].k_ring = k_ring;
        hmeta[0].df_ring[b].v_ring = v_ring;
    }
    BatchStepMeta* dmeta = nullptr;
    LAB_CHECK(cudaMalloc(&dmeta, sizeof(BatchStepMeta)));
    LAB_CHECK(cudaMemcpy(dmeta, hmeta.data(), sizeof(BatchStepMeta), cudaMemcpyHostToDevice));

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
            csv.row({"df2", cfg, variant, "rep", std::to_string(i),
                     std::to_string(st.samples_ms[i]), "", "", "", "", "", "", "", "", ""});
        csv.row({"df2", cfg, variant, "stats", "", "",
                 std::to_string(st.median), std::to_string(st.mean),
                 std::to_string(st.stddev), std::to_string(st.cv),
                 std::to_string(st.min_ms), std::to_string(st.max_ms),
                 std::to_string(st.reps_valid), std::to_string(st.reps_total),
                 st.contaminated ? "1" : "0"});
    };
    auto cfg_str = [&](int S) {
        return "B=" + std::to_string(B) + ",blk=" + std::to_string(blk) +
               ",pa=" + std::to_string(a.pa) + ",layer=" + std::to_string(a.layer) +
               ",S=" + std::to_string(S);
    };

    if (a.occupancy) {
        lab::print_occupancy("split1_batch<7>", k_df_sliding_attn_mma_split1_batch_s<7>, 256, 0);
        lab::print_occupancy("split1_batch<14>", k_df_sliding_attn_mma_split1_batch_s<14>, 256, 0);
        lab::print_occupancy("split2<14>", k_df_sliding_attn_split2_s<14>, 128, 0);
    }

    // Reference host (slot-wise)
    std::vector<__nv_bfloat16> ref_out;
    if (a.do_ref) {
        ref_out.resize(qkv_n);
        df2_reference(hq.data(), hk.data(), hv.data(), h_ring.data(), h_ring.data(),
                      ref_out.data(), B, blk, a.pa, a.layer);
        std::printf("reference host calcolata (B=%d blk=%d pa=%d layer=%d)\n", B, blk,
                    a.pa, a.layer);
    }

    std::vector<__nv_bfloat16> out_host(qkv_n);
    auto run_and_fetch = [&](int S) {
        LAB_CHECK(cudaMemset(attn_out, 0, qkv_n * 2));
        launch_dispatch(S, q_buf, k_buf, v_buf, dmeta, a.layer, split_o, split_ml,
                        attn_out, B, blk, stream);
        LAB_CHECK(cudaStreamSynchronize(stream));
        LAB_CHECK(cudaMemcpy(out_host.data(), attn_out, qkv_n * 2, cudaMemcpyDeviceToHost));
    };

    // A/B mode
    if (a.ab) {
        if (a.ab_pair.size() != 2) { std::fprintf(stderr, "--ab richiede S1,S2\n"); return 2; }
        const int Sa = std::atoi(a.ab_pair[0].c_str()), Sb = std::atoi(a.ab_pair[1].c_str());
        std::printf("\n-- A/B alternato: A=S%d vs B=S%d (reps=%d, warmup=%d) --\n", Sa, Sb,
                    a.reps, a.warmup);
        auto fa = [&](cudaStream_t st) { launch_dispatch(Sa, q_buf, k_buf, v_buf, dmeta, a.layer, split_o, split_ml, attn_out, B, blk, st); };
        auto fb = [&](cudaStream_t st) { launch_dispatch(Sb, q_buf, k_buf, v_buf, dmeta, a.layer, split_o, split_ml, attn_out, B, blk, st); };
        lab::ABStats ab = lab::ab_bench(("df2 S=" + std::to_string(Sa)).c_str(), fa,
                                        ("df2 S=" + std::to_string(Sb)).c_str(), fb,
                                        a.warmup, a.reps, stream);
        csv_stats(cfg_str(Sa), "A", ab.a);
        csv_stats(cfg_str(Sb), "B", ab.b);
        // equivalenza numerica A vs B
        run_and_fetch(Sa);
        std::vector<__nv_bfloat16> oa = out_host;
        run_and_fetch(Sb);
        lab::CmpResult c = lab::compare_bf16(oa.data(), out_host.data(), qkv_n,
                                             a.tol_ab_abs, a.tol_ab_rel);
        lab::print_cmp(("df2 equiv S" + std::to_string(Sa) + "->S" + std::to_string(Sb)).c_str(),
                       c, a.tol_ab_abs, a.tol_ab_rel);
        if (!a.manifest_path.empty())
            lab::write_manifest(a.manifest_path, "df2-ab", a.sha, a.branch,
                                {{"sa", std::to_string(Sa)}, {"sb", std::to_string(Sb)},
                                 {"B", std::to_string(B)}, {"blk", std::to_string(blk)},
                                 {"pa", std::to_string(a.pa)}, {"layer", std::to_string(a.layer)},
                                 {"seed", std::to_string(a.seed)}, {"reps", std::to_string(a.reps)},
                                 {"warmup", std::to_string(a.warmup)}});
        return c.pass ? 0 : 1;
    }

    // Mode standard: ogni split vs reference + vs baseline (primo della lista)
    std::vector<__nv_bfloat16> base_out;
    for (size_t vi = 0; vi < a.splits.size(); ++vi) {
        const int S = a.splits[vi];
        std::printf("\n-- variant S=%d (%s) --\n", S, cfg_str(S).c_str());
        run_and_fetch(S);
        if (a.do_ref) {
            lab::CmpResult c = lab::compare_bf16(ref_out.data(), out_host.data(), qkv_n,
                                                 a.tol_ref_abs, a.tol_ref_rel);
            lab::print_cmp(("df2 S=" + std::to_string(S) + " vs ref").c_str(), c,
                           a.tol_ref_abs, a.tol_ref_rel);
            csv.row({"df2", cfg_str(S), "ref-cmp", "stats", "", "", "", "", "", "",
                     std::to_string(c.max_abs), std::to_string(c.max_rel),
                     std::to_string(c.n_diff), "", c.pass ? "0" : "1"});
        }
        if (vi == 0) {
            base_out = out_host;
        } else {
            lab::CmpResult c = lab::compare_bf16(base_out.data(), out_host.data(), qkv_n,
                                                 a.tol_ab_abs, a.tol_ab_rel);
            lab::print_cmp(("df2 S=" + std::to_string(S) + " vs baseline S=" +
                            std::to_string(a.splits[0])).c_str(),
                           c, a.tol_ab_abs, a.tol_ab_rel);
            csv.row({"df2", cfg_str(S), "ab-cmp", "stats", "", "", "", "", "", "",
                     std::to_string(c.max_abs), std::to_string(c.max_rel),
                     std::to_string(c.n_diff), "", c.pass ? "0" : "1"});
        }
        auto f = [&](cudaStream_t st) {
            launch_dispatch(S, q_buf, k_buf, v_buf, dmeta, a.layer, split_o, split_ml,
                            attn_out, B, blk, st);
        };
        lab::BenchStats st = lab::bench(f, a.warmup, a.reps, stream);
        lab::print_stats(("df2 S=" + std::to_string(S)).c_str(), st);
        csv_stats(cfg_str(S), std::to_string(S), st);
    }

    if (!a.manifest_path.empty())
        lab::write_manifest(a.manifest_path, "df2", a.sha, a.branch,
                            {{"splits", [&] { std::string s; for (int x : a.splits) s += std::to_string(x) + ","; return s; }()},
                             {"B", std::to_string(B)}, {"blk", std::to_string(blk)},
                             {"pa", std::to_string(a.pa)}, {"layer", std::to_string(a.layer)},
                             {"seed", std::to_string(a.seed)}, {"reps", std::to_string(a.reps)},
                             {"warmup", std::to_string(a.warmup)},
                             {"tol_ref", std::to_string(a.tol_ref_abs) + "/" + std::to_string(a.tol_ref_rel)},
                             {"tol_ab", std::to_string(a.tol_ab_abs) + "/" + std::to_string(a.tol_ab_rel)}});

    LAB_CHECK(cudaFree(k_ring)); LAB_CHECK(cudaFree(v_ring));
    LAB_CHECK(cudaFree(q_buf)); LAB_CHECK(cudaFree(k_buf)); LAB_CHECK(cudaFree(v_buf));
    LAB_CHECK(cudaFree(attn_out)); LAB_CHECK(cudaFree(split_o)); LAB_CHECK(cudaFree(split_ml));
    LAB_CHECK(cudaFree(dmeta));
    return 0;
}