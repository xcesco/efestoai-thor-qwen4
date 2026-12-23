#!/usr/bin/env bash
# Probe thinking v0.12.0 (stage 6b — correzione di 06-probe, stesso schema di
# v011-update-20261222/05b-thinking-probe).
#
# Artefatti della prima pass (06-probe/, stage 6 di drive.sh):
#   1. i row tl-*/th-* usavano `thinking_level`/`thinking` sulla path CHAT, che
#      non li legge (resolve_thinking_from_body: enable_thinking /
#      reasoning_effort / chat_template_kwargs / ...) -> tutti su default,
#      rumore di sampling (tl-off 1183 reasoning_chars > tl-high 456: non monotono).
#   2. i 3 row anthropic avevano il template JSON senza chiusura `]` dell'array
#      messages -> invalid_request_error (parse error "while parsing array").
# Qui: param corretti sulle TRE surface reali.
#   A. /v1/chat/completions  -> reasoning_effort off|low|high|xhigh + default +
#      fallback booleano enable_thinking / chat_template_kwargs (regressione).
#   B. /v1/messages          -> mapping anthropic thinking (regressione).
#   C. /api/bench            -> thinking_level off|low|high|xhigh + invalido +
#      fallback booleano `thinking` (feature v0.11.0, ri-verificata sui kernel v0.12).
set -uo pipefail
ROOT=/home/odino/git/pico-qwen4
R=$ROOT/benchmarks/results/v012-update-20261223
P=$R/06b-probe
mkdir -p "$P"
: > "$P/latencies.txt"   # truncate: a re-run must not stack stale rows
cd "$ROOT"
set -a; . "$ROOT/.env"; set +a   # PICO_API_KEY (mai in echo)
BASE=http://127.0.0.1:8000
PROMPT="Spiega perche il cielo e azzurro in massimo cinque frasi. Poi indica quante stelle ha il sistema solare."

row_openai() { # $1 label, $2 extra json
    local label=$1 extra=$2 t0 t1
    t0=$(date +%s%N)
    curl -s --max-time 300 "$BASE/v1/chat/completions" \
        -H "Content-Type: application/json" -H "Authorization: Bearer $PICO_API_KEY" \
        -d "{\"model\":\"qwen4\",\"temperature\":0,\"messages\":[{\"role\":\"user\",\"content\":\"$PROMPT\"}],\"max_tokens\":1024$extra}" \
        -o "$P/response-$label.json"
    t1=$(date +%s%N); awk "BEGIN{printf \"%s lat=%.1fs\n\", \"$label\", ($t1-$t0)/1e9}" >> "$P/latencies.txt"
}
row_anthropic() { # $1 label, $2 thinking json
    local label=$1 thinking=$2 t0 t1
    t0=$(date +%s%N)
    curl -s --max-time 300 "$BASE/v1/messages" \
        -H "Content-Type: application/json" -H "Authorization: Bearer $PICO_API_KEY" \
        -d "{\"model\":\"qwen4\",\"temperature\":0,\"max_tokens\":1024,\"messages\":[{\"role\":\"user\",\"content\":\"$PROMPT\"}]$thinking}" \
        -o "$P/response-$label.json"
    t1=$(date +%s%N); awk "BEGIN{printf \"%s lat=%.1fs\n\", \"$label\", ($t1-$t0)/1e9}" >> "$P/latencies.txt"
}
row_bench() { # $1 label, $2 extra json (campo bench spec)
    local label=$1 extra=$2 t0 t1
    t0=$(date +%s%N)
    curl -s --max-time 900 "$BASE/api/bench" \
        -H "Content-Type: application/json" -H "Authorization: Bearer $PICO_API_KEY" \
        -d "{\"mode\":\"decode\",\"concurrency\":[1],\"prompt_type\":\"code\",\"temperature\":0,\"max_tokens\":512$extra}" \
        -o "$P/response-$label.json"
    t1=$(date +%s%N); awk "BEGIN{printf \"%s wall=%.1fs\n\", \"$label\", ($t1-$t0)/1e9}" >> "$P/latencies.txt"
}

# A. chat path openai (plumbing invariato vs v0.11.0 — regressione)
row_openai eff-off     ',"reasoning_effort":"off"'
row_openai eff-low     ',"reasoning_effort":"low"'
row_openai eff-high    ',"reasoning_effort":"high"'
row_openai eff-xhigh   ',"reasoning_effort":"xhigh"'
row_openai eff-default ''
row_openai enth-false  ',"enable_thinking":false'
row_openai ctkw-false  ',"chat_template_kwargs":{"enable_thinking":false}'
# B. chat path anthropic (plumbing invariato — regressione; template chiuso correttamente)
row_anthropic ant-disabled     ',"thinking":{"type":"disabled"}'
row_anthropic ant-budget4000   ',"thinking":{"type":"enabled","budget_tokens":4000}'
row_anthropic ant-default      ''
# C. /api/bench — thinking_level (feature v0.11.0; ri-verifica monotonia su kernel v0.12)
row_bench bench-tl-off     ',"thinking_level":"off"'
row_bench bench-tl-low     ',"thinking_level":"low"'
row_bench bench-tl-high    ',"thinking_level":"high"'
row_bench bench-tl-xhigh   ',"thinking_level":"xhigh"'
row_bench bench-tl-invalid ',"thinking_level":"medium"'  # invalido -> fallback thinking(bool,default false)=off
row_bench bench-th-true    ',"thinking":true'            # fallback booleano -> level high
row_bench bench-th-false   ',"thinking":false'           # fallback booleano -> off

python3 -I - "$P" <<'PYEOF' | tee "$P/probe.txt"
import json, sys, os
P = sys.argv[1]
lat = {}
lf = os.path.join(P, "latencies.txt")
if os.path.exists(lf):
    for line in open(lf):
        p = line.split()
        if len(p) >= 2:
            lat[p[0]] = p[1]

def parse_sse(raw):
    """/api/bench replies with text/event-stream: ~N status events + 1 result + 1 done."""
    result = done = None
    n_status = 0
    ev = None
    for line in raw.splitlines():
        if line.startswith("event:"):
            ev = line[6:].strip()
        elif line.startswith("data:"):
            data = line[5:].strip()
            if not data:
                continue
            if ev == "result":
                result = json.loads(data)
            elif ev == "done":
                done = json.loads(data)
            elif ev == "status":
                n_status += 1
    return result, done, n_status

print("# prompt (A/B): 'Spiega perche il cielo e azzurro in massimo cinque frasi. Poi indica quante stelle ha il sistema solare.' temperature=0 max_tokens=1024")
print("# (C) /api/bench mode=decode concurrency=[1] prompt_type=code temperature=0 max_tokens=512")
for f in sorted(os.listdir(P)):
    if not f.startswith("response-") or not f.endswith(".json"):
        continue
    label = f[len("response-"):-len(".json")]
    raw = open(os.path.join(P, f)).read()
    if raw.lstrip().startswith("event:"):  # bench: SSE stream, not JSON
        try:
            result, done, n_status = parse_sse(raw)
        except Exception as e:
            print(f"{label}\t{lat.get(label,'?')}\tSSE_ERROR\t{e}")
            continue
        if result is None:
            print(f"{label}\t{lat.get(label,'?')}\tSSE_NO_RESULT\tstatus_events={n_status}")
            continue
        err = result.get("error")
        dst = done.get("status") if done else "?"
        ok = dst == "completed" and not err
        print(f"{label}\t{lat.get(label,'?')}\tBENCH\tok={ok}\tdecode_tps={result.get('meanDecodeTps')}"
              f"\tttft_ms={result.get('meanTtftMs')}\ttokens={result.get('totalCompletionTokens')}"
              f"\tal={result.get('al')}\tstreams={result.get('streamsOk')}/{result.get('streamsFailed')}"
              f"\twarmed={result.get('warmed')}\tdone={dst}\terr={err}")
        continue
    try:
        r = json.loads(raw)
    except Exception as e:
        print(f"{label}\tPARSE_ERROR\t{e}"); continue
    if "choices" in r:  # openai chat
        m = r["choices"][0]["message"]
        reasoning = m.get("reasoning_content") or ""
        content = m.get("content") or ""
        ct = r.get("usage", {}).get("completion_tokens", -1)
        rt = r.get("usage", {}).get("completion_tokens_details", {}).get("reasoning_tokens", -1)
        fin = r["choices"][0].get("finish_reason", "?")
        print(f"{label}\t{lat.get(label,'?')}\treasoning_chars={len(reasoning)}\treasoning_tokens={rt}\tcontent_chars={len(content)}\tcompletion_tokens={ct}\tfinish={fin}")
    elif "content" in r and isinstance(r.get("content"), list):  # anthropic
        thinking = sum(len(b.get("thinking", "")) for b in r["content"] if b.get("type") == "thinking")
        text = sum(len(b.get("text", "")) for b in r["content"] if b.get("type") == "text")
        blocks = "+".join(b.get("type", "?") for b in r["content"])
        ot = r.get("usage", {}).get("output_tokens", -1)
        stop = r.get("stop_reason", "?")
        print(f"{label}\t{lat.get(label,'?')}\treasoning_chars={thinking}\tblocks={blocks}\tcontent_chars={text}\toutput_tokens={ot}\tstop={stop}")
    elif isinstance(r, dict) and ("error" in r or "type" in r and r.get("type") == "error"):
        print(f"{label}\t{lat.get(label,'?')}\tERROR\t{json.dumps(r.get('error', r))[:220]}")
    else:  # bench non-SSE shape — defensive
        print(f"{label}\t{lat.get(label,'?')}\tUNEXPECTED\tkeys={sorted(r.keys()) if isinstance(r, dict) else '?'}\traw={json.dumps(r)[:300]}")
PYEOF
echo "PROBE06B_DONE $(date -u +%FT%TZ)"