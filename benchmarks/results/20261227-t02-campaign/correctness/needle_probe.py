#!/usr/bin/env python3
"""T02 minimum evidence-recovery correctness check for the frozen longctx
workloads: send each workload prompt (non-streaming, workload params) and
verify the needle string appears in the completion.

Run OUTSIDE measured windows (one 255K prefill is heavy GPU work).
Usage: PICO_API_KEY=... python3 needle_probe.py <base-url> <runtime-label>
"""
import json, os, sys, time, urllib.request

WORKLOADS = os.path.join(os.path.dirname(__file__), "..", "..", "..",
                          "workloads")
NEEDLE = "ZULU-7-7902699B"
SIZES = ["longctx_32768.json", "longctx_131072.json",
         "longctx_255000_seed7_p25.json"]


def main():
    base = sys.argv[1].rstrip("/")
    label = sys.argv[2] if len(sys.argv) > 2 else "unknown"
    key = os.environ.get("PICO_API_KEY", "")
    headers = {"Content-Type": "application/json"}
    if key:
        headers["Authorization"] = f"Bearer {key}"
    results = []
    for name in SIZES:
        p = os.path.join(WORKLOADS, name)
        wl = json.loads(open(p, encoding="utf-8").read())
        payload = {"model": "qwen4",
                   "messages": [{"role": "user", "content": wl["prompt"]}],
                   "max_tokens": wl.get("params", {}).get("max_tokens", 64),
                   "temperature": wl.get("params", {}).get("temperature", 0.0),
                   "seed": wl.get("params", {}).get("seed", 7)}
        t0 = time.perf_counter()
        req = urllib.request.Request(base + "/v1/chat/completions",
                                     json.dumps(payload).encode(), headers)
        try:
            with urllib.request.urlopen(req, timeout=900) as r:
                d = json.loads(r.read())
            e2e = round(time.perf_counter() - t0, 2)
            msg = d["choices"][0]["message"]
            text = ((msg.get("content") or "")
                    + (msg.get("reasoning_content") or "")
                    + (msg.get("reasoning") or ""))  # vLLM field name
            found = NEEDLE in text
            results.append({"workload": wl.get("id"), "file": name,
                            "needle_found": found, "e2e_s": e2e,
                            "finish": d["choices"][0].get("finish_reason"),
                            "usage": d.get("usage"),
                            "output_head": text[:160]})
        except Exception as e:
            results.append({"workload": wl.get("id"), "file": name,
                            "error": f"{type(e).__name__}: {e}"})
    print(json.dumps({"runtime": label, "base_url": base,
                      "needle": NEEDLE, "results": results}, indent=2))


if __name__ == "__main__":
    main()