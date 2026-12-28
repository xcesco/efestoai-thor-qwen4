#!/usr/bin/env python3
"""Issue #38 — console screenshots (hero + Hardware tab, desktop + mobile)
via geckodriver with the raw W3C WebDriver protocol (no selenium).

Usage:
  issue38-shots.py --base http://127.0.0.1:8000 --key "$PICO_API_KEY" \
      --outdir reports/issue37/screenshots --tag before

Launches a headless firefox, injects the console key into localStorage
(the console reads pico-thor.key), then captures the default view (hero)
and the Hardware tab (#tab=hw) at desktop (1440x900) and mobile (412x915)
sizes. Exits non-zero if a shot cannot be captured.
"""
import argparse
import base64
import json
import subprocess
import sys
import time
import urllib.request

GECKODRIVER = "/snap/bin/geckodriver"


def call(method, url, payload=None, timeout=180):
    data = json.dumps(payload).encode() if payload is not None else None
    r = urllib.request.Request(url, data=data, method=method,
                               headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=timeout) as resp:
        body = json.loads(resp.read().decode())
    if "value" in body and isinstance(body["value"], dict) and "error" in body["value"]:
        raise RuntimeError(f"{method} {url}: {body['value']}")
    return body.get("value", body)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True)
    ap.add_argument("--key", required=True)
    ap.add_argument("--outdir", required=True)
    ap.add_argument("--tag", required=True)
    ap.add_argument("--port", type=int, default=4444)
    ap.add_argument("--scroll-re", default="Inference Engine",
                    help="regex selecting the section to scroll into view")
    ap.add_argument("--precision", action="store_true",
                    help="also shoot the #38 precision block on desktop")
    args = ap.parse_args()

    import os
    os.makedirs(args.outdir, exist_ok=True)

    drv = subprocess.Popen(
        [GECKODRIVER, "--port", str(args.port)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        # wait for the driver
        for _ in range(30):
            try:
                call("GET", f"http://127.0.0.1:{args.port}/status", timeout=5)
                break
            except Exception:
                time.sleep(1)
        else:
            sys.exit("geckodriver did not come up")

        cap = {"alwaysMatch": {"browserName": "firefox",
                               "moz:firefoxOptions": {"args": ["--headless"]}}}
        sess = call("POST", f"http://127.0.0.1:{args.port}/session",
                    {"capabilities": cap})
        sid = sess["sessionId"]
        base = f"http://127.0.0.1:{args.port}/session/{sid}"

        def ev(script):
            return call("POST", f"{base}/execute/sync",
                        {"script": script, "args": []})

        def shoot(name, w, h, url, wait_js, scroll_js=None):
            call("POST", f"{base}/window/rect", {"width": w, "height": h})
            # about:blank first: a hash-only navigation is same-document and
            # would not re-run the page init (the #tab=... hash is read once)
            call("POST", f"{base}/url", {"url": "about:blank"})
            call("POST", f"{base}/url", {"url": url})
            # seed the key once (localStorage), then let the page boot
            ev(f"localStorage.setItem('pico-thor.key', {json.dumps(args.key)}); 1")
            ev("location.reload()")
            for _ in range(60):
                time.sleep(1)
                try:
                    if ev(wait_js):
                        break
                except Exception:
                    pass
            else:
                print(f"WARN {name}: wait condition never met", file=sys.stderr)
            time.sleep(3)  # let a poll cycle redraw
            if scroll_js:
                ev(scroll_js)
                time.sleep(1)
            png = call("GET", f"{base}/screenshot")
            path = f"{args.outdir}/{args.tag}-{name}.png"
            with open(path, "wb") as f:
                f.write(base64.b64decode(png))
            print(f"shot {path}")

        drawn = ("return document.querySelector('#gpu-hero').childElementCount > 0"
                 " || document.querySelector('#p-hw .cells') != null")
        to_panel = "document.querySelector('#panel').scrollIntoView({block:'start'}); 1"
        shoot("hero-desktop", 1440, 900, args.base + "/", drawn)
        cells_js = "return document.querySelector('#p-hw .cells') != null"
        # the analytics blocks sit below the fold on desktop: scroll to the
        # section whose heading matches --scroll-re (issue #37 aimed it at the
        # engine-memory block; issue #38 passes "Precision" for its own block)
        def scroll_js_for(text):
            return ("(() => { const h = [...document.querySelectorAll('#p-hw *')]"
                    ".filter(e => e.textContent.length < 60"
                    " && new RegExp(" + json.dumps(text) + ", 'i').test(e.textContent))[0];"
                    " if (h) h.scrollIntoView({block:'start'}); return 1 })()")
        shoot("hw-desktop", 1440, 900, args.base + "/#tab=hw", cells_js)
        shoot("hw-desktop-engine", 1440, 900, args.base + "/#tab=hw", cells_js,
              scroll_js_for(args.scroll_re))
        if args.precision:
            shoot("hw-desktop-precision", 1440, 900, args.base + "/#tab=hw", cells_js,
                  scroll_js_for("Precision per component"))
        shoot("hero-mobile", 412, 915, args.base + "/", drawn)
        shoot("hw-mobile", 412, 915, args.base + "/#tab=hw",
              "return document.querySelector('#p-hw .cells') != null", to_panel)

        call("DELETE", f"{base}")
    finally:
        drv.terminate()
        drv.wait(timeout=10)


if __name__ == "__main__":
    main()