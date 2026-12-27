// ============================================================================
// lab_gdn.cu — banco GDN inter-chunk (Epic #30, T02 / issue #32).
//
// A/B a livello di kernel tra:
//   A) k_gdn_inter_chunk_tcgen05_v2_wave1_2p5<false>  <<<14, 256, 216.1 KiB>>>
//      (default v0.14.0: 1 CTA/SM, 512 col TMEM, 2.0/2.5 head per CTA)
//   B) k_gdn_inter_chunk_tcgen05_v2                   <<<32, 128, 80.06 KiB>>>
//      (fallback: 1 CTA/head, 256 col TMEM; candidato 2 CTA/SM su 20 SM)
// con gli STESSI buffer d'ingresso (W/Q/K/U/g/S) e restore per-replica in
// fase di correttezza (i kernel mutano U e S in-place).
//
// Modalità "path": run_gdn_chunk64_tiled completo (cammino unit-test,
// conv_w=nullptr) per latenza per-contesto 8K–32K; la maschera
// PICO_GDN_OPT_MASK è una statica function-local → una maschera per
// processo (A/B del percorso con due invocazioni del runner).
//
// Include il TU gdn.cu (accesso ai kernel/template interni) + dense.o.
// ============================================================================

#include "lab_util.cuh"
#include "gdn.cu"

#include <cublas_v2.h>

#include <cstdlib>
#include <string>
#include <vector>

using namespace pico;
using namespace lab;

namespace {

struct Args {
    bool path_mode = false;             // false = micro A/B kernel
    std::vector<int> chunks = {4, 10};  // micro: n_chunks per launch (4 = kGdnMacroChunks, 10 = default v0.14)
    std::vector<int> ts = {8192, 32768};// path: token per chiamata
    int reps = 7;
    int warmup = 2;
    uint32_t seed = 42;
    bool occupancy = false;
    bool residency = false;
    bool force = false;
    double tol_ab_abs = 0.03, tol_ab_rel = 0.03; // equivalenza A-vs-B (bf16 O/U, f32 S)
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
        "uso: lab-gdn [--path] [--chunks 4,10] [--t 8192,32768] [--reps N] "
        "[--warmup N] [--seed S] [--occupancy] [--residency] [--force]\n"
        "             [--csv P] [--manifest P] [--sha S] [--branch B] "
        "[--tol-ab-abs X] [--tol-ab-rel Y]\n"
        "  micro (default): A/B wave1_2p5(14 CTA) vs v2(32 CTA) a parita' buffer\n"
        "  --path:          run_gdn_chunk64_tiled completo; usa PICO_GDN_OPT_MASK "
        "dall'ambiente\n"
        "                 (default 240674623 = wave1_2p5; 240150335 = fallback v2)\n");
}

bool parse_args(int argc, char** argv, Args& a) {
    for (int i = 1; i < argc; ++i) {
        std::string k = argv[i];
        auto nx = [&](const char* n) -> const char* {
            if (i + 1 >= argc) { std::printf("%s: manca valore\n", n); std::exit(2); }
            return argv[++i];
        };
        if (k == "--path") a.path_mode = true;
        else if (k == "--chunks") split_ints(nx("--chunks"), a.chunks);
        else if (k == "--t") split_ints(nx("--t"), a.ts);
        else if (k == "--reps") a.reps = std::atoi(nx("--reps"));
        else if (k == "--warmup") a.warmup = std::atoi(nx("--warmup"));
        else if (k == "--seed") a.seed = (uint32_t)std::strtoul(nx("--seed"), nullptr, 10);
        else if (k == "--occupancy") a.occupancy = true;
        else if (k == "--residency") a.residency = true;
        else if (k == "--force") a.force = true;
        else if (k == "--tol-ab-abs") a.tol_ab_abs = std::atof(nx("--tol-ab-abs"));
        else if (k == "--tol-ab-rel") a.tol_ab_rel = std::atof(nx("--tol-ab-rel"));
        else if (k == "--csv") a.csv_path = nx("--csv");
        else if (k == "--manifest") a.manifest_path = nx("--manifest");
        else if (k == "--sha") a.sha = nx("--sha");
        else if (k == "--branch") a.branch = nx("--branch");
        else if (k == "-h" || k == "--help") { usage(); std::exit(0); }
        else { std::printf("opzione sconosciuta: %s\n", k.c_str()); usage(); return false; }
    }
    return true;
}

// Impostazione attributi identica alla produzione (gdn.cu:9308-9313).
void set_kernel_attrs() {
    LAB_CHECK(cudaFuncSetAttribute(
        k_gdn_inter_chunk_tcgen05_v2,
        cudaFuncAttributeMaxDynamicSharedMemorySize, kGdnTc05V2SmemBytes));
    LAB_CHECK(cudaFuncSetAttribute(
        k_gdn_inter_chunk_tcgen05_v2,
        cudaFuncAttributePreferredSharedMemoryCarveout, cudaSharedmemCarveoutMaxShared));
    LAB_CHECK(cudaFuncSetAttribute(
        k_gdn_inter_chunk_tcgen05_v2_wave1_2p5<false>,
        cudaFuncAttributeMaxDynamicSharedMemorySize, kGdnTc05V2Wave1SmemBytes));
    LAB_CHECK(cudaFuncSetAttribute(
        k_gdn_inter_chunk_tcgen05_v2_wave1_2p5<false>,
        cudaFuncAttributePreferredSharedMemoryCarveout, cudaSharedmemCarveoutMaxShared));
    LAB_CHECK(cudaFuncSetAttribute(
        k_gdn_inter_chunk_tcgen05_v2_wave1_2p5<true>,
        cudaFuncAttributeMaxDynamicSharedMemorySize, kGdnTc05V2Wave1SmemBytes));
    LAB_CHECK(cudaFuncSetAttribute(
        k_gdn_inter_chunk_tcgen05_v2_wave1_2p5<true>,
        cudaFuncAttributePreferredSharedMemoryCarveout, cudaSharedmemCarveoutMaxShared));
}

// Micro A/B su un n_chunks dato. Restituisce false su FAIL di correttezza
// (la misura prosegue comunque: il verdetto tiene conto di entrambi).
bool micro_one_nchunks(const Args& a, cudaStream_t stream, Csv& csv, int nc) {
    const size_t nW = (size_t)nc * kGdnVHeads * kGdnB * 128; // [nc,32,64,128]
    const size_t nQK = (size_t)nc * kGdnKHeads * kGdnB * 128; // [nc,16,64,128]
    const size_t nG = (size_t)nc * kGdnVHeads * kGdnB;        // [nc,32,64]
    const size_t nS = (size_t)kGdnVHeads * 128 * 128;         // [32,128,128] f32

    // Host: tensori deterministici + copie pristine (U/S mutano in-place).
    std::vector<__nv_bfloat16> h_W(nW), h_Q(nQK), h_K(nQK), h_U(nW);
    std::vector<float> h_g(nG), h_S(nS);
    fill_bf16(h_W.data(), nW, a.seed + 11, 0.5f);
    fill_bf16(h_Q.data(), nQK, a.seed + 12, 0.5f);
    fill_bf16(h_K.data(), nQK, a.seed + 13, 0.5f);
    fill_bf16(h_U.data(), nW, a.seed + 14, 0.5f);
    fill_f32(h_g.data(), nG, a.seed + 15, 0.05f);
    for (auto& v : h_g) v = -std::fabs(v); // decay log-cumulative non positivi
    fill_f32(h_S.data(), nS, a.seed + 16, 0.1f);
    std::vector<__nv_bfloat16> u0 = h_U; // pristine
    std::vector<float> s0 = h_S;         // pristine

    __nv_bfloat16 *d_W, *d_Q, *d_K, *d_U, *d_O;
    float *d_g, *d_S;
    LAB_CHECK(cudaMalloc(&d_W, nW * 2));
    LAB_CHECK(cudaMalloc(&d_Q, nQK * 2));
    LAB_CHECK(cudaMalloc(&d_K, nQK * 2));
    LAB_CHECK(cudaMalloc(&d_U, nW * 2));
    LAB_CHECK(cudaMalloc(&d_O, nW * 2));
    LAB_CHECK(cudaMalloc(&d_g, nG * 4));
    LAB_CHECK(cudaMalloc(&d_S, nS * 4));
    LAB_CHECK(cudaMemcpy(d_W, h_W.data(), nW * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(d_Q, h_Q.data(), nQK * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(d_K, h_K.data(), nQK * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(d_g, h_g.data(), nG * 4, cudaMemcpyHostToDevice));

    auto restore_us = [&]() {
        LAB_CHECK(cudaMemcpyAsync(d_U, u0.data(), nW * 2, cudaMemcpyHostToDevice, stream));
        LAB_CHECK(cudaMemcpyAsync(d_S, s0.data(), nS * 4, cudaMemcpyHostToDevice, stream));
    };
    auto launch_A = [&](cudaStream_t st) {
        k_gdn_inter_chunk_tcgen05_v2_wave1_2p5<false>
            <<<14, 256, kGdnTc05V2Wave1SmemBytes, st>>>(
                d_W, d_Q, d_U, d_K, d_O, d_g, d_S, nc, true, nullptr);
    };
    auto launch_B = [&](cudaStream_t st) {
        k_gdn_inter_chunk_tcgen05_v2
            <<<kGdnVHeads, 128, kGdnTc05V2SmemBytes, st>>>(
                d_W, d_Q, d_U, d_K, d_O, d_g, d_S, nc, true);
    };

    bool ok = true;
    // ---- correttezza: A e B dagli STESSI ingressi pristine ------------------
    std::vector<__nv_bfloat16> oA(nW), oB(nW), uA(nW), uB(nW);
    std::vector<float> sA(nS), sB(nS);
    {
        restore_us();
        launch_A(stream);
        LAB_CHECK(cudaStreamSynchronize(stream));
        LAB_CHECK(cudaMemcpy(oA.data(), d_O, nW * 2, cudaMemcpyDeviceToHost));
        LAB_CHECK(cudaMemcpy(uA.data(), d_U, nW * 2, cudaMemcpyDeviceToHost));
        LAB_CHECK(cudaMemcpy(sA.data(), d_S, nS * 4, cudaMemcpyDeviceToHost));
    }
    {
        restore_us();
        launch_B(stream);
        LAB_CHECK(cudaStreamSynchronize(stream));
        LAB_CHECK(cudaMemcpy(oB.data(), d_O, nW * 2, cudaMemcpyDeviceToHost));
        LAB_CHECK(cudaMemcpy(uB.data(), d_U, nW * 2, cudaMemcpyDeviceToHost));
        LAB_CHECK(cudaMemcpy(sB.data(), d_S, nS * 4, cudaMemcpyDeviceToHost));
    }
    CmpResult co = compare_bf16(oA.data(), oB.data(), nW, a.tol_ab_abs, a.tol_ab_rel);
    CmpResult cu = compare_bf16(uA.data(), uB.data(), nW, a.tol_ab_abs, a.tol_ab_rel);
    CmpResult cs = compare_f32(sA.data(), sB.data(), nS, a.tol_ab_abs, a.tol_ab_rel);
    std::printf("nc=%d correttezza B-vs-A (baseline wave1_2p5):\n", nc);
    print_cmp("  O (bf16)", co, a.tol_ab_abs, a.tol_ab_rel);
    print_cmp("  U (bf16)", cu, a.tol_ab_abs, a.tol_ab_rel);
    print_cmp("  S (f32)", cs, a.tol_ab_abs, a.tol_ab_rel);
    ok = co.pass && cu.pass && cs.pass;
    if (!ok) csv.row({"gdn", "micro", std::to_string(nc), "cmp", "-", "-",
                      std::to_string(co.max_abs), std::to_string(cu.max_abs),
                      std::to_string(cs.max_abs), "FAIL"});
    else csv.row({"gdn", "micro", std::to_string(nc), "cmp", "-", "-",
                  std::to_string(co.max_abs), std::to_string(cu.max_abs),
                  std::to_string(cs.max_abs), "PASS"});

    // ---- timing: A/B alternato (i kernel mutano U/S; il timing e'
    //      data-invariant, la correttezza e' misurata sopra con restore) ----
    ABStats ab = ab_bench("A wave1_2p5 (14 CTA)", launch_A,
                          "B v2 (32 CTA)", launch_B, a.warmup, a.reps, stream);
    for (int i = 0; i < ab.a.reps_valid; ++i)
        csv.row({"gdn", "micro", std::to_string(nc), "A_wave1_2p5",
                 std::to_string(i), std::to_string(ab.a.samples_ms[i]), "", "", "", ""});
    for (int i = 0; i < ab.b.reps_valid; ++i)
        csv.row({"gdn", "micro", std::to_string(nc), "B_v2_32cta",
                 std::to_string(i), std::to_string(ab.b.samples_ms[i]), "", "", "", ""});
    double delta = (ab.a.median > 0 && ab.b.median > 0)
                       ? (ab.b.median / ab.a.median - 1.0) * 100.0 : 0.0;
    csv.row({"gdn", "micro", std::to_string(nc), "delta", "-",
             std::to_string(delta), "", "", "", ok ? "cmp_ok" : "cmp_fail"});
    std::printf("nc=%d delta mediana B-vs-A: %+.2f%% (correttezza %s)\n", nc, delta,
                ok ? "PASS" : "FAIL");

    LAB_CHECK(cudaFree(d_W)); LAB_CHECK(cudaFree(d_Q)); LAB_CHECK(cudaFree(d_K));
    LAB_CHECK(cudaFree(d_U)); LAB_CHECK(cudaFree(d_O));
    LAB_CHECK(cudaFree(d_g)); LAB_CHECK(cudaFree(d_S));
    return ok;
}

// Residenza empirica di V2: l'API di occupancy dice 1 block/SM (limite
// registri), ma il test decisivo e' il tempo a griglia crescente:
//   t(20) ~ t(14)  -> >=20 CTA concorrenti (1 wave fino a 20 SM)
//   t(32) ~ t(20)  -> 2 CTA/SM residenti (32 CTA in una wave su 16 SM)
//   t(32) ~ 2x t(20) -> 1 CTA/SM (32 CTA = 2 wave)
bool residency_probe(const Args& a, cudaStream_t stream, Csv& csv, int nc) {
    const size_t nW = (size_t)nc * kGdnVHeads * kGdnB * 128;
    const size_t nQK = (size_t)nc * kGdnKHeads * kGdnB * 128;
    const size_t nG = (size_t)nc * kGdnVHeads * kGdnB;
    const size_t nS = (size_t)kGdnVHeads * 128 * 128;
    std::vector<__nv_bfloat16> h_W(nW), h_Q(nQK), h_K(nQK), h_U(nW);
    std::vector<float> h_g(nG), h_S(nS);
    fill_bf16(h_W.data(), nW, a.seed + 11, 0.5f);
    fill_bf16(h_Q.data(), nQK, a.seed + 12, 0.5f);
    fill_bf16(h_K.data(), nQK, a.seed + 13, 0.5f);
    fill_bf16(h_U.data(), nW, a.seed + 14, 0.5f);
    fill_f32(h_g.data(), nG, a.seed + 15, 0.05f);
    for (auto& v : h_g) v = -std::fabs(v);
    fill_f32(h_S.data(), nS, a.seed + 16, 0.1f);
    __nv_bfloat16 *d_W, *d_Q, *d_K, *d_U, *d_O;
    float *d_g, *d_S;
    LAB_CHECK(cudaMalloc(&d_W, nW * 2)); LAB_CHECK(cudaMalloc(&d_Q, nQK * 2));
    LAB_CHECK(cudaMalloc(&d_K, nQK * 2)); LAB_CHECK(cudaMalloc(&d_U, nW * 2));
    LAB_CHECK(cudaMalloc(&d_O, nW * 2)); LAB_CHECK(cudaMalloc(&d_g, nG * 4));
    LAB_CHECK(cudaMalloc(&d_S, nS * 4));
    LAB_CHECK(cudaMemcpy(d_W, h_W.data(), nW * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(d_Q, h_Q.data(), nQK * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(d_K, h_K.data(), nQK * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(d_g, h_g.data(), nG * 4, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(d_U, h_U.data(), nW * 2, cudaMemcpyHostToDevice));
    LAB_CHECK(cudaMemcpy(d_S, h_S.data(), nS * 4, cudaMemcpyHostToDevice));
    auto launch_g = [&](int G) {
        return [&, G](cudaStream_t st) {
            k_gdn_inter_chunk_tcgen05_v2
                <<<G, 128, kGdnTc05V2SmemBytes, st>>>(
                    d_W, d_Q, d_U, d_K, d_O, d_g, d_S, nc, true);
        };
    };
    std::vector<double> med;
    for (int G : {14, 20, 32}) {
        BenchStats st = bench(launch_g(G), a.warmup, a.reps, stream);
        print_stats((std::string("v2 residency grid=") + std::to_string(G)).c_str(), st);
        med.push_back(st.median);
        csv.row({"gdn", "residency", std::to_string(nc), "grid=" + std::to_string(G),
                 "-", std::to_string(st.median), "", "", "", ""});
    }
    std::printf("rapporti: t32/t20=%.3f t20/t14=%.3f (=> 2 CTA/SM se t32/t20~1; "
                "1 CTA/SM se t32/t20~2)\n", med[2] / med[1], med[1] / med[0]);
    csv.row({"gdn", "residency", std::to_string(nc), "ratios", "-",
             std::to_string(med[2] / med[1]), std::to_string(med[1] / med[0]),
             "", "", ""});
    LAB_CHECK(cudaFree(d_W)); LAB_CHECK(cudaFree(d_Q)); LAB_CHECK(cudaFree(d_K));
    LAB_CHECK(cudaFree(d_U)); LAB_CHECK(cudaFree(d_O));
    LAB_CHECK(cudaFree(d_g)); LAB_CHECK(cudaFree(d_S));
    return true;
}

// Percorso completo run_gdn_chunk64_tiled (unit test: conv_w=nullptr).
// La maschera GDN e' una statica function-local: una maschera per processo.
bool path_mode(const Args& a, cudaStream_t stream, Csv& csv) {
    cublasHandle_t cublas = nullptr;
    CUBLAS_CHECK(cublasCreate(&cublas));
    const char* mask_env = std::getenv("PICO_GDN_OPT_MASK");
    const char* mc_env = std::getenv("PICO_GDN_MACRO_CHUNKS");
    std::printf("path: PICO_GDN_OPT_MASK=%s PICO_GDN_MACRO_CHUNKS=%s\n",
                mask_env ? mask_env : "(default 240674623)",
                mc_env ? mc_env : "(default 10)");
    bool ok = true;
    for (int T : a.ts) {
        if (T < 64) { std::printf("T=%d saltato (<64)\n", T); continue; }
        const size_t nQKV = (size_t)T * kGdnQKVDim;      // [T, 8192] bf16
        const size_t nGB = (size_t)T * kGdnVHeads;       // [T, 32] f32
        const size_t nO = (size_t)T * kGdnVDim;          // [T, 4096] bf16
        const size_t nS = (size_t)kGdnVHeads * 128 * 128;
        std::vector<__nv_bfloat16> h_qkv(nQKV);
        std::vector<float> h_g(nGB), h_beta(nGB), h_S(nS);
        fill_bf16(h_qkv.data(), nQKV, a.seed + 21, 0.25f);
        fill_f32(h_g.data(), nGB, a.seed + 22, 0.05f);
        for (auto& v : h_g) v = -std::fabs(v);
        fill_f32(h_beta.data(), nGB, a.seed + 23, 0.5f, true);
        fill_f32(h_S.data(), nS, a.seed + 24, 0.1f);

        __nv_bfloat16 *d_qkv, *d_o;
        float *d_g, *d_beta, *d_S;
        void* scratch = nullptr;
        LAB_CHECK(cudaMalloc(&d_qkv, nQKV * 2));
        LAB_CHECK(cudaMalloc(&d_o, nO * 2));
        LAB_CHECK(cudaMalloc(&d_g, nGB * 4));
        LAB_CHECK(cudaMalloc(&d_beta, nGB * 4));
        LAB_CHECK(cudaMalloc(&d_S, nS * 4));
        LAB_CHECK(cudaMalloc(&scratch, (size_t)32 << 20)); // >= 24 MiB richiesto
        LAB_CHECK(cudaMemcpy(d_qkv, h_qkv.data(), nQKV * 2, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(d_g, h_g.data(), nGB * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(d_beta, h_beta.data(), nGB * 4, cudaMemcpyHostToDevice));
        LAB_CHECK(cudaMemcpy(d_S, h_S.data(), nS * 4, cudaMemcpyHostToDevice));

        auto run = [&](cudaStream_t st) {
            run_gdn_chunk64_tiled(cublas, d_S, nullptr, nullptr, d_qkv, nullptr,
                                  nullptr, d_g, d_beta, nullptr, nullptr, nullptr,
                                  d_o, scratch, T, true, st);
        };
        BenchStats stt = bench(run, a.warmup, a.reps, stream);
        print_stats((std::string("path T=") + std::to_string(T)).c_str(), stt);

        // impronta uscite (somma + max abs) per confronto cross-run
        std::vector<__nv_bfloat16> h_o(nO);
        LAB_CHECK(cudaMemcpy(h_o.data(), d_o, nO * 2, cudaMemcpyDeviceToHost));
        double sum = 0, mx = 0;
        for (auto v : h_o) { double x = v; sum += x; mx = std::max(mx, std::fabs(x)); }
        std::printf("  out_v fingerprint: sum=%.6e max|.|=%.6e\n", sum, mx);

        csv.row({"gdn", "path", std::to_string(T),
                 mask_env ? mask_env : "default",
                 std::to_string(stt.median), std::to_string(stt.cv),
                 std::to_string(sum), std::to_string(mx), "", ""});
        for (int i = 0; i < stt.reps_valid; ++i)
            csv.row({"gdn", "path", std::to_string(T), "rep",
                     std::to_string(i), std::to_string(stt.samples_ms[i]),
                     "", "", "", ""});

        LAB_CHECK(cudaFree(d_qkv)); LAB_CHECK(cudaFree(d_o));
        LAB_CHECK(cudaFree(d_g)); LAB_CHECK(cudaFree(d_beta));
        LAB_CHECK(cudaFree(d_S)); LAB_CHECK(cudaFree(scratch));
    }
    cublasDestroy(cublas);
    return ok;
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
                g.ok ? "ok" : g.reason.c_str(), g.mem_available_mb, g.swap_free_mb,
                g.cuda_free_gib);
    if (!g.ok && !a.force) { std::printf("gate fallito: usare --force per forzare\n"); return 3; }

    cudaStream_t stream;
    LAB_CHECK(cudaStreamCreate(&stream));
    gpu_warmup(400);
    set_kernel_attrs();

    Csv csv;
    if (!a.csv_path.empty()) {
        csv.open(a.csv_path);
        csv.header_row({"family", "mode", "cfg", "variant", "rep", "ms_or_val",
                        "aux1", "aux2", "aux3", "note"});
    }

    if (a.occupancy) {
        print_occupancy("wave1_2p5<false>", k_gdn_inter_chunk_tcgen05_v2_wave1_2p5<false>,
                        256, kGdnTc05V2Wave1SmemBytes);
        print_occupancy("wave1_2p5<true>", k_gdn_inter_chunk_tcgen05_v2_wave1_2p5<true>,
                        256, kGdnTc05V2Wave1SmemBytes);
        print_occupancy("v2 (32 CTA)", k_gdn_inter_chunk_tcgen05_v2,
                        128, kGdnTc05V2SmemBytes);
        // probe: attributi realmente impostati + limite registri/SMEM
        cudaFuncAttributes fa{};
        LAB_CHECK(cudaFuncGetAttributes(&fa, k_gdn_inter_chunk_tcgen05_v2));
        std::printf("probe v2: numRegs=%d maxDynamicSmem=%zu staticSmem=%zu\n",
                    fa.numRegs, (size_t)fa.maxDynamicSharedSizeBytes,
                    (size_t)fa.sharedSizeBytes);
        int nb_reg = 0;
        cudaOccupancyMaxActiveBlocksPerMultiprocessor(&nb_reg,
            k_gdn_inter_chunk_tcgen05_v2, 128, 0);
        std::printf("probe v2: occupancy con smem=0 (limite registi): %d block/SM\n", nb_reg);
        cudaDeviceProp p{};
        LAB_CHECK(cudaGetDeviceProperties(&p, 0));
        std::printf("probe v2: smemPerSM=%zu smemPerBlockOptin=%zu regsPerSM=%d\n",
                    p.sharedMemPerMultiprocessor, p.sharedMemPerBlockOptin,
                    p.regsPerMultiprocessor);
    }

    bool ok = true;
    if (a.path_mode) ok = path_mode(a, stream, csv);
    else {
        if (a.residency) {
            for (int nc : a.chunks) residency_probe(a, stream, csv, nc);
        }
        for (int nc : a.chunks) ok = micro_one_nchunks(a, stream, csv, nc) && ok;
    }

    if (!a.manifest_path.empty()) {
        const char* mask_env = std::getenv("PICO_GDN_OPT_MASK");
        write_manifest(a.manifest_path, "gdn", a.sha, a.branch, {
            {"mode", a.path_mode ? "path" : "micro"},
            {"chunks", [ &]{ std::string s; for (int c : a.chunks) { if (!s.empty()) s += ","; s += std::to_string(c); } return s; }() },
            {"ts", [ &]{ std::string s; for (int t : a.ts) { if (!s.empty()) s += ","; s += std::to_string(t); } return s; }() },
            {"reps", std::to_string(a.reps)},
            {"warmup", std::to_string(a.warmup)},
            {"seed", std::to_string(a.seed)},
            {"PICO_GDN_OPT_MASK", mask_env ? mask_env : "default"},
            {"tol_ab_abs", std::to_string(a.tol_ab_abs)},
            {"tol_ab_rel", std::to_string(a.tol_ab_rel)},
            {"mem_gate", g.reason},
        });
    }
    std::printf("lab-gdn: %s\n", ok ? "OK" : "FAIL (correttezza)");
    LAB_CHECK(cudaStreamDestroy(stream));
    return ok ? 0 : 1;
}