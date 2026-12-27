#!/usr/bin/env python3
"""T02 adapter (minimale, esterno al client congelato): long-context
multi-session stress a concorrenza N (default 4).

Il protocollo congelato (jetson_bench.py) esegue i sonde longctx solo in
serie (C1); lo stress C4 "compatibile con memoria" richiesto dalla issue
viene eseguito con questo adattatore esterno, con le stesse definizioni
di metrica del client (TTFT = primo delta non vuoto, inclusi i delta di
ragionamento; token da usage; TPOT = (e2e-ttft)/(ct-1)).

Per ogni size: N sessioni concorrenti (1 thread ciascuna) sullo stesso
prompt del workload congelato; prima/dopo si campiona /metrics (runtime
vLLM: delta di admission_rejections_total, prompt_tokens_total,
prefix_cache_*) e si salvano gli scarti.

Usage:
  PICO_API_KEY=... python3 longctx_c4_stress.py <base-url> <runtime-label> \
      [--sizes 32768,131072] [--sessions 4] [--out FILE.json]

NOTA: 4 sessioni da 255000 token (~1.02M prompt token) sono al limite
della kv_cache_size_tokens del recipe vLLM (~1.10M token, max-num-seqs 4):
size esclusa dal default; da tentare solo con --sizes 255000, con il
risultato comunque registrato (positivo o negativo).
"""
import json
import os
import sys
import threading
import time
import urllib.request

WORKLOADS = os.path.normpath(os.path.join(
    os.path.dirname(__file__), "..", "..", "..", "workloads"))
SIZE_FILES = {
    32768: "longctx_32768.json",
    131072: "longctx_131072.json",
    255000: "longctx_255000_seed7_p25.json",
}
METRIC_KEYS = (
    "vllm:admission_rejections_total",
    "vllm:prompt_tokens_total",
    "vllm:generation_tokens_total",
    "vllm:prefix_cache_hits_total",
    "vllm:prefix_cache_queries_total",
    "vllm:prompt_tokens_cached_total",
)


def http_json(url, key, timeout=30):
    headers = {}
    if key:
        headers["Authorization"] = f"Bearer {key}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


def scrape_metrics(base, key):
    """Return {metric_name: value} for the vllm:* keys, or None."""
    try:
        req = urllib.request.Request(base + "/metrics")
        if key:
            req.add_header("Authorization", f"Bearer {key}")
        with urllib.request.urlopen(req, timeout=15) as r:
            text = r.read().decode("utf-8", "replace")
    except Exception:
        return None
    out = {}
    for line in text.splitlines():
        if line.startswith("#"):
            continue
        name = line.split("{", 1)[0].split(" ", 1)[0]
        if name in METRIC_KEYS:
            try:
                out[name] = out.get(name, 0.0) + float(line.rsplit(" ", 1)[1])
            except (ValueError, IndexError):
                pass
    return out or None


def one_session(base, key, wl, timeout):
    payload = {"model": "qwen4",
               "messages": [{"role": "user", "content": wl["prompt"]}],
               "max_tokens": wl.get("params", {}).get("max_tokens", 64),
               "temperature": wl.get("params", {}).get("temperature", 0.0),
               "seed": wl.get("params", {}).get("seed", 7),
               "stream": True,
               "stream_options": {"include_usage": True}}
    headers = {"Content-Type": "application/json"}
    if key:
        headers["Authorization"] = f"Bearer {key}"
    req = urllib.request.Request(base + "/v1/chat/completions",
                                json.dumps(payload).encode(), headers)
    rec = {"status": "error", "error": None}
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            ttft = None
            n_deltas = 0
            usage = None
            finish = None
            for raw in r:
                line = raw.decode("utf-8", "replace").strip()
                if not line.startswith("data:"):
                    continue
                data = line[5:].strip()
                if data == "[DONE]":
                    break
                try:
                    chunk = json.loads(data)
                except json.JSONDecodeError:
                    continue
                if chunk.get("usage"):
                    usage = chunk["usage"]
                for choice in chunk.get("choices") or []:
                    delta = choice.get("delta") or {}
                    text = (delta.get("content")
                            or delta.get("reasoning_content")
                            or delta.get("reasoning") or "")
                    if text:
                        n_deltas += 1
                        if ttft is None:
                            ttft = time.perf_counter() - t0
                    if choice.get("finish_reason"):
                        finish = choice["finish_reason"]
        e2e = time.perf_counter() - t0
        ct = (usage or {}).get("completion_tokens") or n_deltas
        rec.update({
            "status": "ok", "ttft_s": ttft, "e2e_s": e2e,
            "n_deltas": n_deltas, "usage": usage, "finish_reason": finish,
            "output_tok_s": round(ct / e2e, 3) if e2e > 0 and ct else None,
            "tpot_s": round((e2e - ttft) / (ct - 1), 5)
            if ttft is not None and ct and ct > 1 else None,
        })
    except Exception as e:  # noqa: BLE001 — record, non propagate
        rec["error"] = f"{type(e).__name__}: {e}"
        rec["e2e_s"] = round(time.perf_counter() - t0, 3)
    return rec


def main():
    base = sys.argv[1].rstrip("/")
    label = sys.argv[2] if len(sys.argv) > 2 else "unknown"
    sizes = [32768, 131072]
    sessions = 4
    out_path = None
    args = sys.argv[3:]
    i = 0
    while i < len(args):
        if args[i] == "--sizes":
            sizes = [int(s) for s in args[i + 1].split(",")]
            i += 2
        elif args[i] == "--sessions":
            sessions = int(args[i + 1])
            i += 2
        elif args[i] == "--out":
            out_path = args[i + 1]
            i += 2
        else:
            raise SystemExit(f"unknown arg {args[i]}")
    key = os.environ.get("PICO_API_KEY", "")
    timeout = float(os.environ.get("STRESS_TIMEOUT", "900"))

    results = {"runtime": label, "base_url": base, "sessions": sessions,
               "started_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ",
                                            time.gmtime()), "sizes": {}}
    for size in sizes:
        wl = json.loads(open(os.path.join(WORKLOADS, SIZE_FILES[size]),
                             encoding="utf-8").read())
        m0 = scrape_metrics(base, key)
        t_start = time.perf_counter()
        entry = results["sizes"].setdefault(str(size), {})
        recs = entry.setdefault("sessions", [])
        lock = threading.Lock()

        def worker():
            rec = one_session(base, key, wl, timeout)
            with lock:
                recs.append(rec)

        threads = [threading.Thread(target=worker) for _ in range(sessions)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        wall = round(time.perf_counter() - t_start, 2)
        m1 = scrape_metrics(base, key)
        entry = results["sizes"][str(size)]
        entry["wall_s"] = wall
        entry["workload_id"] = wl.get("id")
        if m0 is not None and m1 is not None:
            entry["metrics_delta"] = {
                k: round(m1.get(k, 0.0) - m0.get(k, 0.0), 3)
                for k in METRIC_KEYS if k in m1 or k in m0}
        ok = [s for s in entry["sessions"] if s["status"] == "ok"]
        entry["n_ok"] = len(ok)
        entry["n_error"] = len(entry["sessions"]) - len(ok)
        ttfts = sorted(s["ttft_s"] for s in ok if s.get("ttft_s") is not None)
        entry["ttft_s_p50"] = ttfts[len(ttfts) // 2] if ttfts else None
    results["finished_utc"] = time.strftime("%Y-%m-%dT%H:%M:%SZ",
                                            time.gmtime())
    text = json.dumps(results, indent=2, ensure_ascii=False)
    print(text)
    if out_path:
        with open(out_path, "w", encoding="utf-8") as f:
            f.write(text + "\n")


if __name__ == "__main__":
    main()