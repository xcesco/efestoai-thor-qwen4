#pragma once
// ============================================================================
// lab_util.cuh —-utilità comuni del banco CUDA "20-SM Lab" (Epic #30, T01).
//
// Fornisce a tutte le famiglie lab (df2/gdn/moe/qsa/lm):
//   - misure con CUDA events (warm-up, repliche, mediana/dispersione);
//   - protocollo A/B alternato (ordine invertito a replica dispari);
//   - confronto numerico candidate-vs-baseline con tolleranze;
//   - tensori sintetici deterministici (seed fisso, std::mt19937);
//   - gate fail-closed di memoria unificata (MemAvailable/SwapFree/cudaFree);
//   - manifest JSON hardware/software;
//   - writer CSV.
//
// Nessuna dipendenza oltre CUDA runtime/host: i lab includevano il TU del
// kernel originale e usano direttamente i suoi kernel/launcher (contratto
// in docs/harness.md).
// ============================================================================

#include <cuda_runtime.h>
#include <cuda_bf16.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <functional>
#include <random>
#include <string>
#include <vector>

#define LAB_CHECK(x)                                                            \
    do {                                                                        \
        cudaError_t e_ = (x);                                                   \
        if (e_ != cudaSuccess) {                                                \
            std::fprintf(stderr, "LAB CHECK FAIL %s:%d: %s\n", __FILE__,        \
                         __LINE__, cudaGetErrorString(e_));                     \
            std::exit(2);                                                       \
        }                                                                       \
    } while (0)

namespace lab {

// ---------------------------------------------------------------------------
// 1. Inventory device (stampa + campi per il manifest)
// ---------------------------------------------------------------------------
struct DeviceInfo {
    std::string name;
    int sms = 0;
    int cc_major = 0, cc_minor = 0;
    double clock_mhz = 0.0;
    int l2_mib = 0;
    size_t smem_per_sm = 0;
    size_t smem_optin = 0;
    int regs_per_sm = 0;
    size_t cuda_free = 0, cuda_total = 0; // byte

    void query(int dev = 0) {
        cudaDeviceProp p{};
        LAB_CHECK(cudaGetDeviceProperties(&p, dev));
        name = p.name;
        sms = p.multiProcessorCount;
        cc_major = p.major;
        cc_minor = p.minor;
        int v = 0;
        if (cudaDeviceGetAttribute(&v, cudaDevAttrClockRate, dev) == cudaSuccess)
            clock_mhz = v / 1000.0;
        l2_mib = (int)(p.l2CacheSize >> 20);
        smem_per_sm = p.sharedMemPerMultiprocessor;
        smem_optin = p.sharedMemPerBlockOptin;
        regs_per_sm = p.regsPerMultiprocessor;
        LAB_CHECK(cudaMemGetInfo((size_t*)&cuda_free, &cuda_total));
    }

    void print() const {
        std::printf(
            "device: %s | SMs=%d | cc=%d.%d | clock~%.0f MHz | L2=%d MiB | "
            "smem/SM=%zu KiB | regs/SM=%d | cudaFree=%.2f GiB / total=%.2f GiB\n",
            name.c_str(), sms, cc_major, cc_minor, clock_mhz, l2_mib,
            smem_per_sm / 1024, regs_per_sm, cuda_free / 1073741824.0,
            cuda_total / 1073741824.0);
    }
};

// ---------------------------------------------------------------------------
// 1b. Warm-up GPU: il clock di Thor sale da idle; senza burn le prime mesure
//     sono sistematicamente lente (osservato 2026-12-27: 0.16 vs 0.044 ms).
//     Burn a banda su 64 MiB per `ms` millisecondi prima della misura.
// ---------------------------------------------------------------------------
__global__ void lab_warm_kernel(float* p, size_t n) {
    const size_t i0 = (size_t)blockIdx.x * blockDim.x + threadIdx.x;
    const size_t stride = (size_t)gridDim.x * blockDim.x;
    for (size_t i = i0; i < n; i += stride) p[i] = p[i] * 1.000001f + 1e-6f;
}

inline void gpu_warmup(int ms = 400) {
    float* p = nullptr;
    if (cudaMalloc(&p, (size_t)64 << 20) != cudaSuccess) return;
    cudaMemset(p, 0, (size_t)64 << 20);
    const size_t n = (size_t)16 << 20; // 64 MiB di float
    auto t0 = std::chrono::steady_clock::now();
    for (;;) {
        lab_warm_kernel<<<4096, 256>>>(p, n);
        cudaDeviceSynchronize();
        auto el = std::chrono::duration_cast<std::chrono::milliseconds>(
                      std::chrono::steady_clock::now() - t0)
                      .count();
        if (el >= ms) break;
    }
    cudaFree(p);
}

// ---------------------------------------------------------------------------
// 2. Misura temporale: CUDA events, warm-up, repliche, statistiche
// ---------------------------------------------------------------------------
struct BenchStats {
    std::vector<double> samples_ms; // tutte le repliche valide (ms)
    double median = 0, mean = 0, stddev = 0, cv = 0, min_ms = 0, max_ms = 0;
    int reps_valid = 0, reps_total = 0;
    bool contaminated = false; // es.: gate memoria fallito a metà run
};

using LaunchFn = std::function<void(cudaStream_t)>;

// Esegue `warmup` lanci di warm-up poi `reps` repliche misurate (eventi per
// replica, sync a replica). `pre`/`post` opzionali per setup/teardown per
// replica (es. reset buffer). cv_limit: oltre tale CV la replica è segnalata
// (non scartata) e stats.contaminated può essere marcato dal chiamante.
inline BenchStats bench(const LaunchFn& fn, int warmup, int reps,
                        cudaStream_t stream, const std::function<void()>& pre = nullptr,
                        const std::function<void()>& post = nullptr,
                        double cv_limit = 0.10) {
    BenchStats st;
    st.reps_total = reps;
    cudaEvent_t e0, e1;
    LAB_CHECK(cudaEventCreate(&e0));
    LAB_CHECK(cudaEventCreate(&e1));
    for (int i = 0; i < warmup; ++i) {
        if (pre) pre();
        fn(stream);
        LAB_CHECK(cudaStreamSynchronize(stream));
    }
    for (int i = 0; i < reps; ++i) {
        if (pre) pre();
        LAB_CHECK(cudaEventRecord(e0, stream));
        fn(stream);
        LAB_CHECK(cudaEventRecord(e1, stream));
        LAB_CHECK(cudaStreamSynchronize(stream));
        float ms = 0.f;
        LAB_CHECK(cudaEventElapsedTime(&ms, e0, e1));
        st.samples_ms.push_back((double)ms);
        if (post) post();
    }
    cudaEventDestroy(e0);
    cudaEventDestroy(e1);
    std::sort(st.samples_ms.begin(), st.samples_ms.end());
    st.reps_valid = (int)st.samples_ms.size();
    if (st.reps_valid > 0) {
        double sum = 0;
        for (double v : st.samples_ms) sum += v;
        st.mean = sum / st.reps_valid;
        st.median = st.samples_ms[st.reps_valid / 2];
        st.min_ms = st.samples_ms.front();
        st.max_ms = st.samples_ms.back();
        double acc = 0;
        for (double v : st.samples_ms) acc += (v - st.mean) * (v - st.mean);
        st.stddev = st.reps_valid > 1 ? std::sqrt(acc / (st.reps_valid - 1)) : 0.0;
        st.cv = st.mean > 0 ? st.stddev / st.mean : 0.0;
        st.contaminated = st.cv > cv_limit;
    }
    return st;
}

inline void print_stats(const char* tag, const BenchStats& st) {
    std::printf(
        "%-28s reps=%d/%d median=%.4f ms mean=%.4f sd=%.4f cv=%.2f%% "
        "min=%.4f max=%.4f%s\n",
        tag, st.reps_valid, st.reps_total, st.median, st.mean, st.stddev,
        st.cv * 100.0, st.min_ms, st.max_ms, st.contaminated ? " [CV!]:" : "");
}

// ---------------------------------------------------------------------------
// 3. A/B alternato: due configurazioni, ordine invertito a replica dispari.
//    Restituisce le stats di entrambi; il delta mediana è del chiamante.
// ---------------------------------------------------------------------------
struct ABStats {
    BenchStats a, b;
};

inline ABStats ab_bench(const char* tag_a, const LaunchFn& fa, const char* tag_b,
                        const LaunchFn& fb, int warmup, int reps,
                        cudaStream_t stream) {
    ABStats out;
    // warm-up separati (stessi protocolli)
    out.a = bench(fa, warmup, 0, stream);
    out.b = bench(fb, warmup, 0, stream);
    cudaEvent_t e0, e1;
    LAB_CHECK(cudaEventCreate(&e0));
    LAB_CHECK(cudaEventCreate(&e1));
    auto run_one = [&](const LaunchFn& f, std::vector<double>& dst) {
        LAB_CHECK(cudaEventRecord(e0, stream));
        f(stream);
        LAB_CHECK(cudaEventRecord(e1, stream));
        LAB_CHECK(cudaStreamSynchronize(stream));
        float ms = 0.f;
        LAB_CHECK(cudaEventElapsedTime(&ms, e0, e1));
        dst.push_back((double)ms);
    };
    std::vector<double> va, vb;
    for (int i = 0; i < reps; ++i) {
        if (i & 1) { run_one(fb, vb); run_one(fa, va); } // ordine invertito
        else       { run_one(fa, va); run_one(fb, vb); }
    }
    cudaEventDestroy(e0);
    cudaEventDestroy(e1);
    auto finalize = [](std::vector<double> v, BenchStats& st, int reps_total) {
        std::sort(v.begin(), v.end());
        st.samples_ms = v;
        st.reps_valid = (int)v.size();
        st.reps_total = reps_total;
        if (!v.empty()) {
            double sum = 0;
            for (double x : v) sum += x;
            st.mean = sum / v.size();
            st.median = v[v.size() / 2];
            st.min_ms = v.front();
            st.max_ms = v.back();
            double acc = 0;
            for (double x : v) acc += (x - st.mean) * (x - st.mean);
            st.stddev = v.size() > 1 ? std::sqrt(acc / (v.size() - 1)) : 0.0;
            st.cv = st.mean > 0 ? st.stddev / st.mean : 0.0;
            st.contaminated = st.cv > 0.10;
        }
    };
    finalize(va, out.a, reps);
    finalize(vb, out.b, reps);
    print_stats(tag_a, out.a);
    print_stats(tag_b, out.b);
    if (out.a.median > 0 && out.b.median > 0)
        std::printf("%-28s delta mediana B-vs-A: %+.2f%%\n", tag_b,
                    (out.b.median / out.a.median - 1.0) * 100.0);
    return out;
}

// ---------------------------------------------------------------------------
// 4. Confronto numerico (float o bf16) con tolleranze assolute/relative
// ---------------------------------------------------------------------------
struct CmpResult {
    double max_abs = 0, max_rel = 0, rms_rel = 0;
    size_t n = 0, n_diff = 0; // n_diff: elementi oltre tolleranza
    bool pass = true;
};

template <typename T>
inline CmpResult compare_impl(const T* ref, const T* cand, size_t n,
                              double tol_abs, double tol_rel) {
    CmpResult r;
    r.n = n;
    double rms = 0;
    size_t nd = 0;
    for (size_t i = 0; i < n; ++i) {
        double a = (double)ref[i], c = (double)cand[i];
        double ad = std::fabs(a - c);
        double rel = ad / (std::fabs(a) + 1e-12);
        r.max_abs = std::max(r.max_abs, ad);
        r.max_rel = std::max(r.max_rel, rel);
        rms += ad * ad;
        if (ad > tol_abs && rel > tol_rel) ++nd;
    }
    r.rms_rel = n ? std::sqrt(rms / n) : 0;
    r.n_diff = nd;
    r.pass = (nd == 0);
    return r;
}

inline CmpResult compare_f32(const float* ref, const float* cand, size_t n,
                             double tol_abs, double tol_rel) {
    return compare_impl<float>(ref, cand, n, tol_abs, tol_rel);
}
inline CmpResult compare_bf16(const __nv_bfloat16* ref, const __nv_bfloat16* cand,
                              size_t n, double tol_abs, double tol_rel) {
    return compare_impl<__nv_bfloat16>(ref, cand, n, tol_abs, tol_rel);
}

inline void print_cmp(const char* tag, const CmpResult& r, double tol_abs,
                      double tol_rel) {
    std::printf(
        "%-28s n=%zu max|d|=%.3e max_rel=%.3e rms=%.3e out_of_tol=%zu -> %s "
        "(tol_abs=%.1e tol_rel=%.1e)\n",
        tag, r.n, r.max_abs, r.max_rel, r.rms_rel, r.n_diff, r.pass ? "PASS" : "FAIL",
        tol_abs, tol_rel);
}

// ---------------------------------------------------------------------------
// 5. Tensori sintetici deterministici (seed fisso)
// ---------------------------------------------------------------------------
inline void fill_f32(float* p, size_t n, uint32_t seed, float scale = 1.0f,
                     bool normal = false) {
    std::mt19937 g(seed);
    std::normal_distribution<float> nd(0.0f, 1.0f);
    std::uniform_real_distribution<float> ud(-1.0f, 1.0f);
    for (size_t i = 0; i < n; ++i)
        p[i] = scale * (normal ? nd(g) : ud(g));
}

inline void fill_bf16(__nv_bfloat16* p, size_t n, uint32_t seed,
                      float scale = 1.0f, bool normal = false) {
    std::mt19937 g(seed);
    std::normal_distribution<float> nd(0.0f, 1.0f);
    std::uniform_real_distribution<float> ud(-1.0f, 1.0f);
    for (size_t i = 0; i < n; ++i) {
        float v = scale * (normal ? nd(g) : ud(g));
        p[i] = __float2bfloat16_rn(v);
    }
}

// Riempie un pattern deterministico "pos-dipendente" (usato dai ring KV
// DFlash2: rp = pos % cap, così reference e kernel vedono gli stessi dati).
inline void fill_bf16_indexed(__nv_bfloat16* p, size_t outer, size_t inner,
                              uint32_t seed) {
    std::mt19937 g(seed);
    std::normal_distribution<float> nd(0.0f, 1.0f);
    for (size_t o = 0; o < outer; ++o) {
        // stream per-outer riproducibile e indipendente dall'ordine di scan
        std::mt19937 h(g());
        for (size_t i = 0; i < inner; ++i) p[o * inner + i] = __float2bfloat16_rn(nd(h));
    }
}

// ---------------------------------------------------------------------------
// 6. Gate fail-closed di memoria unificata
// ---------------------------------------------------------------------------
struct MemGate {
    bool ok = true;
    std::string reason;
    long mem_available_mb = 0;
    long swap_free_mb = 0;
    double cuda_free_gib = 0;
};

inline long proc_meminfo_kb(const char* key) {
    std::ifstream f("/proc/meminfo");
    std::string line;
    while (std::getline(f, line)) {
        if (line.compare(0, std::strlen(key), key) == 0) {
            // "MemAvailable:  123456 kB"
            const char* c = line.c_str() + std::strlen(key);
            while (*c == ' ' || *c == ':') ++c;
            return std::atol(c);
        }
    }
    return -1;
}

inline MemGate mem_gate(long min_avail_mb, long min_swap_free_mb,
                        double min_cuda_free_gib) {
    MemGate g;
    g.mem_available_mb = proc_meminfo_kb("MemAvailable") / 1024;
    g.swap_free_mb = proc_meminfo_kb("SwapFree") / 1024;
    DeviceInfo d;
    d.query();
    g.cuda_free_gib = d.cuda_free / 1073741824.0;
    if (g.mem_available_mb < 0) { g.ok = false; g.reason = "MemAvailable illeggibile"; }
    else if (g.mem_available_mb < min_avail_mb) {
        g.ok = false;
        g.reason = "MemAvailable " + std::to_string(g.mem_available_mb) + " MiB < " +
                   std::to_string(min_avail_mb) + " MiB";
    }
    if (g.ok && g.swap_free_mb >= 0 && g.swap_free_mb < min_swap_free_mb) {
        g.ok = false;
        g.reason = "SwapFree " + std::to_string(g.swap_free_mb) + " MiB < " +
                   std::to_string(min_swap_free_mb) + " MiB";
    }
    if (g.ok && g.cuda_free_gib < min_cuda_free_gib) {
        g.ok = false;
        g.reason = "cudaFree " + std::to_string(g.cuda_free_gib) + " GiB < " +
                   std::to_string(min_cuda_free_gib) + " GiB";
    }
    if (g.ok) g.reason = "ok";
    return g;
}

// ---------------------------------------------------------------------------
// 7. Occupancy (procura: quante block/SMresidenti per la grid del kernel)
// ---------------------------------------------------------------------------
template <typename K>
inline void print_occupancy(const char* tag, K kernel, int threads,
                            size_t smem_bytes) {
    int nb = 0;
    cudaError_t e = cudaOccupancyMaxActiveBlocksPerMultiprocessor(
        &nb, kernel, threads, smem_bytes);
    if (e == cudaSuccess)
        std::printf("occupancy %-24s: %d block/SM (threads=%d smem=%zu B)\n", tag,
                    nb, threads, smem_bytes);
    else
        std::printf("occupancy %-24s: n/d (%s)\n", tag, cudaGetErrorString(e));
}

// ---------------------------------------------------------------------------
// 8. CSV e manifest JSON
// ---------------------------------------------------------------------------
struct Csv {
    std::ofstream os;
    bool opened = false;
    void open(const std::string& path) {
        os.open(path);
        opened = os.is_open();
    }
    void header_row(const std::vector<std::string>& cols) {
        if (!opened) return;
        for (size_t i = 0; i < cols.size(); ++i)
            os << (i ? "," : "") << cols[i];
        os << "\n";
    }
    void row(const std::vector<std::string>& vals) {
        if (!opened) return;
        for (size_t i = 0; i < vals.size(); ++i) os << (i ? "," : "") << vals[i];
        os << "\n";
    }
};

inline std::string json_escape(const std::string& s) {
    std::string o;
    for (char c : s) {
        if (c == '"' || c == '\\') { o += '\\'; o += c; }
        else if (c == '\n') o += "\\n";
        else o += c;
    }
    return o;
}

// Manifest: device + runtime CUDA + versioni compile-time + SHA git + data.
// `extra` = coppie chiave/valore specificate dal lab (config, seed, tol, ...).
inline void write_manifest(const std::string& path, const std::string& family,
                           const std::string& git_sha, const std::string& git_branch,
                           const std::vector<std::pair<std::string, std::string>>& extra) {
    DeviceInfo d;
    d.query();
    int rv = 0;
    cudaRuntimeGetVersion(&rv);
    std::string nvcc_s = "host-cpp";
#ifdef __CUDACC__
    nvcc_s = "CUDA " + std::to_string(__CUDACC_VER_MAJOR__) + "." +
             std::to_string(__CUDACC_VER_MINOR__);
#endif
    std::ofstream os(path);
    os << "{\n";
    os << "  \"family\": \"" << json_escape(family) << "\",\n";
    os << "  \"git_sha\": \"" << json_escape(git_sha) << "\",\n";
    os << "  \"git_branch\": \"" << json_escape(git_branch) << "\",\n";
    os << "  \"pico_pin\": \"5a127b9ffb2101dd37402215681098c31b3d40ab\",\n";
    os << "  \"nvcc\": \"" << json_escape(nvcc_s) << "\",\n";
    os << "  \"cuda_runtime\": " << rv << ",\n";
    os << "  \"device\": {\n";
    os << "    \"name\": \"" << json_escape(d.name) << "\",\n";
    os << "    \"sms\": " << d.sms << ",\n";
    os << "    \"cc\": \"" << d.cc_major << "." << d.cc_minor << "\",\n";
    os << "    \"clock_mhz\": " << d.clock_mhz << ",\n";
    os << "    \"l2_mib\": " << d.l2_mib << ",\n";
    os << "    \"smem_per_sm_kib\": " << (d.smem_per_sm / 1024) << ",\n";
    os << "    \"cuda_free_gib\": " << (d.cuda_free / 1073741824.0) << ",\n";
    os << "    \"cuda_total_gib\": " << (d.cuda_total / 1073741824.0) << "\n";
    os << "  },\n";
    os << "  \"extra\": {";
    for (size_t i = 0; i < extra.size(); ++i)
        os << (i ? ", " : "") << "\"" << json_escape(extra[i].first) << "\": \""
           << json_escape(extra[i].second) << "\"";
    os << "}\n}\n";
    os.close();
}

} // namespace lab