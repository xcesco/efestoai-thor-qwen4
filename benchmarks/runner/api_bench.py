#!/usr/bin/env python3
"""Client for the engine's built-in POST /api/bench (SSE) — Phase 7C.

Reproduces the upstream README benchmark methodology exactly: the engine
runs the whole bench server-side (true concurrency, engine-measured decode
windows, engine token counts) and streams status/result/done events.

Usage:
  python3 -I benchmarks/runner/api_bench.py --base-url http://127.0.0.1:8030 \
      --out repro/api_bench_decode_code.json \
      --body '{"mode":"decode","concurrency":[1],"prompt_type":"code","max_tokens":256,"temperature":0,"thinking":false,"start_ctx":0,"flush_cache":true}'

Saves every SSE event verbatim; prints the `result` events.
"""
import argparse
import json
import os
import sys
import time
import urllib.request


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8030")
    ap.add_argument("--body", required=True, help="JSON bench spec")
    ap.add_argument("--out", required=True)
    ap.add_argument("--timeout", type=int, default=1800)
    args = ap.parse_args()

    json.loads(args.body)  # fail fast on malformed body
    # v0.14: /api/bench is authenticated (401 without key) — Bearer from
    # PICO_API_KEY when set (T03/issue #23).
    headers = {"Content-Type": "application/json"}
    key = os.environ.get("PICO_API_KEY", "")
    if key:
        headers["Authorization"] = f"Bearer {key}"
    req = urllib.request.Request(
        args.base_url.rstrip("/") + "/api/bench",
        args.body.encode(), headers)

    events = []
    ev = "message"
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=args.timeout) as r:
        for raw in r:
            line = raw.decode("utf-8", errors="replace").rstrip("\r\n")
            if line.startswith("event:"):
                ev = line[len("event:"):].strip()
            elif line.startswith("data:"):
                try:
                    data = json.loads(line[len("data:"):].strip())
                except json.JSONDecodeError:
                    data = {"_raw": line[len("data:"):].strip()}
                events.append({"event": ev, "wall_s": round(time.time() - t0, 3), "data": data})
                if ev == "result":
                    print("[result]", json.dumps(data, ensure_ascii=False)[:2000], flush=True)
                if ev == "done":
                    break

    with open(args.out, "w", encoding="utf-8") as f:
        json.dump({"body": json.loads(args.body), "events": events,
                   "total_wall_s": round(time.time() - t0, 3)}, f, indent=1, ensure_ascii=False)
    n_status = sum(1 for e in events if e["event"] == "status")
    n_result = sum(1 for e in events if e["event"] == "result")
    print(f"saved {args.out}: {len(events)} events ({n_status} status, {n_result} result) "
          f"in {round(time.time() - t0, 1)}s")
    if n_result == 0:
        # pi mode ends with done{status:completed} and final per-slot stats
        # inside the last pi_state event; accept that as success.
        done_ok = any(e["event"] == "done" and e["data"].get("status") == "completed"
                      for e in events)
        if done_ok:
            print("completed via done event (no result event; pi stats in last pi_state)",
                  flush=True)
        else:
            print("WARNING: no result event received", file=sys.stderr)
            sys.exit(1)


if __name__ == "__main__":
    main()