#!/usr/bin/env python3
"""Stability / soak suite (Phase 3-5 residual) for efestoai-agx-thor-qwen4.

Long-running validation on the served engine:
  1. soak: N sequential chat requests (round-robin prompt set, exercises
     prefix cache), per-request wall time and usage recorded;
  2. health polling every K requests, abort after 3 consecutive failures;
  3. multi-turn growth: one session with growing history (prefix-cache reuse
     under context growth);
  4. concurrency micro-bursts (optional, --concurrency >= 2);
  5. drift analysis: median latency first vs last quartile;
  6. memory tracking: host MemAvailable before/after (unified memory leak
     heuristic, no root needed).

Pass criteria (all must hold): zero request failures, service healthy at
end, latency drift ratio <= DRIFT_FAIL (report always), MemAvailable drop
<= MEM_DROP_GIB_FAIL (report always). Nothing is assumed: every number here
is measured against the live service.
"""
import argparse
import json
import os
import re
import statistics
import sys
import time
import urllib.request
import urllib.error
from pathlib import Path

API_KEY = os.environ.get("PICO_API_KEY", "")


def auth_h(headers=None):
    """Bearer auth headers; PICO_API_KEY is set since the 2026-12-21 cut-over."""
    h = dict(headers or {})
    if API_KEY:
        h["Authorization"] = f"Bearer {API_KEY}"
    return h


DRIFT_WARN = 1.5
DRIFT_FAIL = 2.0
MEM_DROP_GIB_FAIL = 8.0

PROMPTS = [
    "Scrivi una breve descrizione del jetson agx thor.",
    "Elenca tre vantaggi della quantizzazione NVFP4.",
    "Spiega in due frasi cosa e un prefix cache.",
    "Dammi un esempio di funzione Python che filtra una lista.",
    "Qual e la differenza tra TTFT e TPOT?",
]


def http_json(base, path, payload=None, timeout=300):
    if payload is None:
        req = urllib.request.Request(base + path, headers=auth_h())
    else:
        req = urllib.request.Request(base + path, json.dumps(payload).encode(),
                                     auth_h({"Content-Type": "application/json"}))
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.status, json.loads(r.read().decode())


def mem_available_gib():
    with open("/proc/meminfo") as f:
        for line in f:
            if line.startswith("MemAvailable:"):
                return int(line.split()[1]) / (1024 * 1024)
    return None


def scrape(base, name):
    """Return a metric value by exact name prefix from /metrics (Prometheus)."""
    try:
        req = urllib.request.Request(base + "/metrics", headers=auth_h())
        with urllib.request.urlopen(req, timeout=30) as r:
            txt = r.read().decode()
    except Exception:
        return None
    for line in txt.splitlines():
        if line.startswith(name + " ") or line.startswith(name + "{"):
            try:
                return float(line.rsplit(" ", 1)[1])
            except (ValueError, IndexError):
                return None
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8000")
    ap.add_argument("--output", required=True, help="path to stability-tests.json")
    ap.add_argument("--requests", type=int, default=150)
    ap.add_argument("--max-tokens", type=int, default=256)
    ap.add_argument("--concurrency", type=int, default=1)
    ap.add_argument("--health-every", type=int, default=10)
    args = ap.parse_args()

    base = args.base_url
    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)

    results = {"base_url": base, "started_utc": time.strftime("%FT%TZ", time.gmtime()),
               "params": vars(args), "checks": [], "failures": []}
    checks = results["checks"]

    def record(name, ok, detail=""):
        checks.append({"test": name, "status": "PASS" if ok else "FAIL", "detail": str(detail)[:400]})
        if not ok:
            results["failures"].append(name)
        print(f"[{'PASS' if ok else 'FAIL'}] {name} {str(detail)[:140]}", flush=True)

    # --- pre-flight ---
    try:
        s, d = http_json(base, "/health")
        record("preflight_health", s == 200 and d.get("status") == "ok", f"status={s} {d}")
        s, d = http_json(base, "/v1/models")
        model = d["data"][0]["id"]
    except Exception as e:
        record("preflight", False, e)
        out.write_text(json.dumps(results, indent=2))
        return 1

    mem0 = mem_available_gib()
    hit0 = scrape(base, "pico_qwen4_prefix_cache_hit_ratio")
    cached0 = scrape(base, "pico_qwen4_prompt_tokens_cached_total")
    results["mem_available_gib_start"] = mem0
    results["prefix_cache_hit_ratio_start"] = hit0
    results["prompt_tokens_cached_start"] = cached0

    # --- 1+2. soak loop ---
    walls = []
    n_fail = 0
    consec_health_fail = 0
    t_start = time.time()
    for i in range(args.requests):
        prompt = PROMPTS[i % len(PROMPTS)]
        try:
            t0 = time.time()
            s, d = http_json(base, "/v1/chat/completions", {
                "model": model, "max_tokens": args.max_tokens,
                "messages": [{"role": "user", "content": prompt}],
            })
            wall = time.time() - t0
            usage = d.get("usage") or {}
            if s == 200 and usage.get("completion_tokens", 0) > 0:
                walls.append(wall)
            else:
                n_fail += 1
                results["failures"].append(f"req{i}")
                print(f"[req {i}] FAIL status={s} usage={usage}", flush=True)
        except Exception as e:
            n_fail += 1
            results["failures"].append(f"req{i}: {e}")
            print(f"[req {i}] EXC {e}", flush=True)
        if (i + 1) % args.health_every == 0:
            try:
                s, _ = http_json(base, "/health", timeout=15)
                ok = s == 200
            except Exception:
                ok = False
            consec_health_fail = 0 if ok else consec_health_fail + 1
            if not ok:
                print(f"[health] FAIL at req {i+1} (consecutive={consec_health_fail})", flush=True)
            if consec_health_fail >= 3:
                record("soak_aborted_health", False, f"3 consecutive health failures at req {i+1}")
                break
    soak_s = time.time() - t_start
    results["soak"] = {"requests": args.requests, "failures": n_fail,
                       "wall_s": round(soak_s, 1),
                       "req_per_s": round(args.requests / soak_s, 3) if soak_s else None}
    record("soak_no_failures", n_fail == 0, f"{n_fail} failures su {args.requests} richieste in {soak_s:.0f}s")

    # --- 3. multi-turn growth ---
    try:
        msgs = [{"role": "user", "content": PROMPTS[0]}]
        turn_walls = []
        turn_ok = True
        for turn in range(8):
            t0 = time.time()
            s, d = http_json(base, "/v1/chat/completions", {
                "model": model, "max_tokens": args.max_tokens, "messages": msgs})
            turn_walls.append(time.time() - t0)
            content = (d.get("choices") or [{}])[0].get("message", {}).get("content", "")
            reasoning = (d.get("choices") or [{}])[0].get("message", {}).get("reasoning_content", "")
            if s != 200 or not (content or reasoning):
                turn_ok = False
                break
            msgs.append({"role": "assistant", "content": (content or reasoning)[:200]})
            msgs.append({"role": "user", "content": f"Continua con un dettaglio aggiuntivo (turno {turn+2})."})
        growth = {"turns": len(turn_walls), "ok": turn_ok,
                  "first_wall_s": round(turn_walls[0], 2) if turn_walls else None,
                  "last_wall_s": round(turn_walls[-1], 2) if turn_walls else None,
                  "history_chars_end": sum(len(m["content"]) for m in msgs)}
        results["multiturn_growth"] = growth
        record("multiturn_growth", turn_ok and len(turn_walls) == 8,
               f"turni={len(turn_walls)}/8 first={growth['first_wall_s']}s last={growth['last_wall_s']}s")
    except Exception as e:
        record("multiturn_growth", False, e)

    # --- 4. concurrency micro-bursts (optional) ---
    if args.concurrency >= 2:
        import concurrent.futures
        burst_fail = 0
        burst_n = 0
        for rnd in range(5):
            def one(j):
                try:
                    s, d = http_json(base, "/v1/chat/completions", {
                        "model": model, "max_tokens": 64,
                        "messages": [{"role": "user", "content": f"Conta fino a 3 (burst {rnd}-{j})."}]})
                    return s == 200 and (d.get("usage") or {}).get("completion_tokens", 0) > 0
                except Exception:
                    return False
            with concurrent.futures.ThreadPoolExecutor(max_workers=args.concurrency) as ex:
                outs = list(ex.map(one, range(args.concurrency)))
            burst_n += len(outs)
            burst_fail += outs.count(False)
        results["concurrency_burst"] = {"requests": burst_n, "failures": burst_fail}
        record("concurrency_burst", burst_fail == 0, f"{burst_fail} fallimenti su {burst_n} richieste (c={args.concurrency})")

    # --- 5. drift analysis ---
    if len(walls) >= 8:
        q = max(1, len(walls) // 4)
        first = statistics.median(walls[:q])
        last = statistics.median(walls[-q:])
        drift = last / first if first > 0 else None
        results["drift"] = {"first_quartile_median_s": round(first, 2),
                             "last_quartile_median_s": round(last, 2),
                             "ratio": round(drift, 3) if drift else None}
        ok = drift is not None and drift <= DRIFT_FAIL
        record("latency_drift", ok,
               f"ratio={drift:.2f} (first={first:.2f}s last={last:.2f}s, soglia warn {DRIFT_WARN}, fail {DRIFT_FAIL})"
               if drift else "dati insufficienti")

    # --- 6. post-state + memory ---
    try:
        s, d = http_json(base, "/health", timeout=15)
        record("post_health", s == 200 and d.get("status") == "ok", f"status={s}")
    except Exception as e:
        record("post_health", False, e)
    mem1 = mem_available_gib()
    hit1 = scrape(base, "pico_qwen4_prefix_cache_hit_ratio")
    cached1 = scrape(base, "pico_qwen4_prompt_tokens_cached_total")
    drop = (mem0 - mem1) if (mem0 is not None and mem1 is not None) else None
    results["mem_available_gib_end"] = mem1
    results["mem_available_drop_gib"] = round(drop, 2) if drop is not None else None
    results["prefix_cache_hit_ratio_end"] = hit1
    results["prompt_tokens_cached_end"] = cached1
    if drop is not None:
        record("memory_no_leak", drop <= MEM_DROP_GIB_FAIL,
               f"MemAvailable {mem0:.1f} -> {mem1:.1f} GiB (drop {drop:.2f} GiB, soglia {MEM_DROP_GIB_FAIL})")
    else:
        record("memory_no_leak", False, "MemAvailable non leggibile")

    results["finished_utc"] = time.strftime("%FT%TZ", time.gmtime())
    results["n_checks"] = len(checks)
    results["n_failures"] = len(results["failures"])
    out.write_text(json.dumps(results, indent=2))
    print(f"\n>>> {len(checks) - len([c for c in checks if c['status']=='FAIL'])}/{len(checks)} check PASS — dettagli in {out}")
    return 1 if results["failures"] else 0


if __name__ == "__main__":
    sys.exit(main())