#!/usr/bin/env python3
"""Issue #37 — telemetry vs real system data.

Reads /proc/meminfo + `free -b` on the host and the dashboard payload from
the container under test, then asserts the Unified Memory — System section
matches the kernel numbers (MemAvailable preferred, Buffers+Cached+
SReclaimable as buffers/cache, swap used/total) and that the engine memory
object is internally consistent (components sum to the total; occupied <=
allocated; device_other >= 0).

Usage: issue37-memcheck.py --base http://127.0.0.1:8010 --key KEY
"""
import argparse
import json
import re
import sys
import urllib.request

GIB = 1024 ** 3


def meminfo():
    out = {}
    for line in open("/proc/meminfo"):
        k, v = line.split(":", 1)
        out[k.strip()] = int(v.strip().split()[0]) * 1024
    return out


def free_b():
    import subprocess
    txt = subprocess.run(["free", "-b"], capture_output=True, text=True).stdout
    line = [l for l in txt.splitlines() if l.startswith("Mem:")][0].split()
    swap = [l for l in txt.splitlines() if l.startswith("Swap:")][0].split()
    return {"total": int(line[1]), "used": int(line[2]), "free": int(line[3]),
            "buffcache": int(line[5]), "swap_total": int(swap[1]),
            "swap_used": int(swap[2])}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True)
    ap.add_argument("--key", required=True)
    args = ap.parse_args()
    r = urllib.request.Request(args.base + "/api/state",
                               headers={"Authorization": f"Bearer {args.key}"})
    d = json.loads(urllib.request.urlopen(r, timeout=10).read())
    hw, eng = d["hardware"], d["engine"]
    mi, fb = meminfo(), free_b()

    fails, checks = [], []

    def chk(name, got, want, tol=0):
        ok = abs(got - want) <= tol
        checks.append((name, got, want, ok))
        if not ok:
            fails.append(name)

    # 1. system RAM vs /proc/meminfo (what `free` shows). The container samples
    # /proc/meminfo a moment before this script reads it on a live host, so the
    # kernel counters drift (page cache moves by GiB between samples): the
    # check is formula parity with `free`, tolerated at 1 GiB.
    DRIFT = GIB
    chk("ram_total == MemTotal", hw.get("ram_total", 0), mi["MemTotal"])
    chk("ram_used == MemTotal-MemAvailable", hw.get("ram_used", 0),
        mi["MemTotal"] - mi["MemAvailable"], tol=DRIFT)
    chk("ram_used == free 'used'", hw.get("ram_used", 0), fb["used"], tol=GIB // 4)
    chk("ram_avail == MemAvailable", hw.get("ram_avail", -1), mi["MemAvailable"],
        tol=DRIFT)
    chk("ram_free == MemFree", hw.get("ram_free", -1), mi["MemFree"], tol=DRIFT)
    chk("ram_buf_cache == Buffers+Cached+SReclaim", hw.get("ram_buf_cache", -1),
        mi["Buffers"] + mi["Cached"] + mi.get("SReclaimable", 0), tol=DRIFT)
    chk("ram_buf_cache == free 'buff/cache'", hw.get("ram_buf_cache", -1),
        fb["buffcache"], tol=GIB // 4)
    chk("swap_total == SwapTotal", hw.get("swap_total", -1), mi["SwapTotal"])
    chk("swap_used == SwapTotal-SwapFree", hw.get("swap_used", -1),
        mi["SwapTotal"] - mi["SwapFree"])

    # 2. engine memory object internal consistency
    m = eng.get("mem")
    if not m:
        fails.append("engine.mem missing")
    else:
        chk("weights_moe+dense+dflash2+vision == weights_total",
            m["weights_moe"] + m["weights_dense"] + m["weights_dflash2"]
            + m["weights_vision"], m["weights_total"])
        chk("weights+k+slot+ws == engine_total",
            m["weights_total"] + m["kv_allocated"] + m["slot_state"]
            + m["workspace"], m["engine_total"])
        chk("kv_occupied <= kv_allocated", m["kv_occupied"],
            min(m["kv_occupied"], m["kv_allocated"]))
        g = d["hardware"]["gpus"][0]
        chk("device_other >= 0", max(0, -m["device_other"]), 0)
        chk("device_other == cudaMemGetInfo used - engine_total",
            m["device_other"], max(0, g["mem_used"] - m["engine_total"]))
        chk("sample_age_s finite", 1 if 0 <= m["sample_age_s"] < 3600 else 0, 1)

    print(f"{'check':52s} {'got':>14s} {'want':>14s}  ok")
    for name, got, want, ok in checks:
        gs = f"{got / GIB:.2f}G" if isinstance(got, int) and got > 1e6 else str(got)
        ws = f"{want / GIB:.2f}G" if isinstance(want, int) and want > 1e6 else str(want)
        print(f"{name:52s} {gs:>14s} {ws:>14s}  {'PASS' if ok else 'FAIL'}")
    print(f"\nmemcheck: PASS={len(checks) - len(fails)}/{len(checks)}"
          + (f" FAIL: {fails}" if fails else ""))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()