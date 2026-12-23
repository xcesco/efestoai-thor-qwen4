#!/usr/bin/env bash
# Drive post-build aggiornamento v0.12.0 (branch update/v012-engine).
# Stages: 1 gate kernel host -> 2 retag -> 3 gate kernel docker (immagine spedita)
#         -> 4 cut-over production -> 5 suite live (api/agentic/multimodal/uncensored)
#         -> 6 probe thinking (regressione) -> 7 bench regressione single-stream
#         -> 8 verifica finale.
# Lancio: bash benchmarks/results/v012-update-20261223/drive.sh
# Convenzioni: log per stage in $R; rc di ogni stage di suite in 05-suite-status.txt;
#              stop duro dopo stage 1/2/3/4 (gate + retag + cut-over), la suite
#              continua anche se un singolo test fallisce (verdetto finale umano).
set -uo pipefail
ROOT=/home/odino/git/pico-qwen4
R=$ROOT/benchmarks/results/v012-update-20261223
IMG_NEW=pico-qwen4-jetson-thor:runtime-cuda135-v12
IMG_OLD=pico-qwen4-jetson-thor:runtime-cuda135-v11   # 93057cac067e = rollback nominato
cd "$ROOT"
set -a; . "$ROOT/.env"; set +a   # PICO_API_KEY per suite+probe+bench (mai in echo)

stage() { echo; echo "=== STAGE $1: $2 === $(date -u +%FT%TZ)"; }

# ---------------------------------------------------------------- 1. gate kernel host
stage 1 "test-engine host (unit test + kernel self-tests sul binario host v0.12.0)"
./scripts/test-engine.sh 2>&1 | tee "$R/01-gate-host.log"
if grep -q "\[FAIL\]" "$R/01-gate-host.log"; then echo "STAGE1 FAIL: [FAIL] nel log"; exit 1; fi
grep -q "test-engine summary" "$R/01-gate-host.log" || { echo "STAGE1 FAIL: summary assente"; exit 1; }

# ---------------------------------------------------------------- 2. retag
stage 2 "retag :runtime -> v12 (rollback nominato: $IMG_OLD)"
docker tag "$IMG_NEW" pico-qwen4-jetson-thor:runtime || { echo "STAGE2 FAIL"; exit 1; }
docker images --format '{{.Repository}}:{{.Tag}} {{.ID}} {{.CreatedSince}}' | grep pico-qwen4 | tee "$R/02-images-post-retag.txt"

# ---------------------------------------------------------------- 3. gate kernel docker
stage 3 "test-engine --docker (kernel self-tests sul binario v0.12.0 spedito)"
./scripts/test-engine.sh --docker 2>&1 | tee "$R/03-gate-docker.log"
if grep -q "\[FAIL\]" "$R/03-gate-docker.log"; then echo "STAGE3 FAIL: [FAIL] nel log"; exit 1; fi
grep -q "test-engine summary" "$R/03-gate-docker.log" || { echo "STAGE3 FAIL: summary assente"; exit 1; }

# ---------------------------------------------------------------- 4. cut-over
stage 4 "cut-over: make down + make up PROFILE=production PORT=8000 HOST=0.0.0.0"
make down 2>&1 | tee "$R/04-cutover.log"
make up PROFILE=production PORT=8000 HOST=0.0.0.0 2>&1 | tee -a "$R/04-cutover.log"
ok=0
for i in $(seq 1 180); do
    curl -fsS --max-time 5 http://127.0.0.1:8000/health >/dev/null 2>&1 && { ok=1; break; }
    sleep 10
done
[ "$ok" = 1 ] || { echo "STAGE4 FAIL: /health mai pronto in 30 min"; exit 1; }
docker logs pico-qwen4 2>&1 | grep -iE "dflash2|drafter|Engine ready|Weights loaded|version|pp" | tail -8 | tee "$R/04-engine-ready.txt"
grep -q "Engine ready" "$R/04-engine-ready.txt" || { echo "STAGE4 FAIL: 'Engine ready' assente"; exit 1; }
grep -qi "DFlash2-Agent" "$R/04-engine-ready.txt" || echo "STAGE4 WARN: drafter DFlash2-Agent non visibile nel log (verificare)"

# ---------------------------------------------------------------- 5. suite live
STATUS=$R/05-suite-status.txt
: > "$STATUS"
stage 5 "test-api (atteso 7/7)"
./scripts/test-api.sh 8000 > "$R/05-test-api.log" 2>&1; echo "test-api rc=$?" | tee -a "$STATUS"
stage 5 "test-agentic (atteso 4/4)"
./scripts/test-agentic.sh 8000 > "$R/05-test-agentic.log" 2>&1; echo "test-agentic rc=$?" | tee -a "$STATUS"
stage 5 "test-multimodal (atteso 3/3)"
./scripts/test-multimodal.sh 8000 > "$R/05-test-multimodal.log" 2>&1; echo "test-multimodal rc=$?" | tee -a "$STATUS"
stage 5 "test-uncensored (atteso 0/15 rifiuti, 0 errori)"
./scripts/test-uncensored.sh 8000 v012 > "$R/05-test-uncensored.log" 2>&1; echo "test-uncensored rc=$?" | tee -a "$STATUS"

# ---------------------------------------------------------------- 6. probe thinking
stage 6 "probe thinking (regressione surface chat/anthropic vs v0.11.0)"
PROBE=$R/06-probe
mkdir -p "$PROBE"
PROMPT="Spiega perche il cielo e azzurro in massimo cinque frasi. Poi indica quante stelle ha il sistema solare."
probe_openai() {  # $1 = label, $2 = extra json field
    local label=$1 extra=$2 t0 t1 lat
    t0=$(date +%s%N)
    curl -s --max-time 300 http://127.0.0.1:8000/v1/chat/completions \
        -H "Content-Type: application/json" -H "Authorization: Bearer $PICO_API_KEY" \
        -d "{\"model\":\"qwen4\",\"messages\":[{\"role\":\"user\",\"content\":\"$PROMPT\"}],\"max_tokens\":1024${extra}}" \
        -o "$PROBE/response-$label.json"
    t1=$(date +%s%N); lat=$(awk "BEGIN{printf \"%.1f\", ($t1-$t0)/1e9}")
    echo "$label lat=${lat}s" >> "$PROBE/latencies.txt"
}
probe_anthropic() { # $1 = label, $2 = thinking json (o vuota)
    local label=$1 thinking=$2 t0 t1 lat
    t0=$(date +%s%N)
    # fix a posteriori: mancava la `]` di chiusura dell'array messages ->
    # invalid_request_error sui 3 row ant-* (prima pass). Surface corrette in
    # 06b-reprobe.sh (06b-probe/), che è il run canonico del probe.
    curl -s --max-time 300 http://127.0.0.1:8000/v1/messages \
        -H "Content-Type: application/json" -H "Authorization: Bearer $PICO_API_KEY" \
        -d "{\"model\":\"qwen4\",\"max_tokens\":1024,\"messages\":[{\"role\":\"user\",\"content\":\"$PROMPT\"}]${thinking}}" \
        -o "$PROBE/response-$label.json"
    t1=$(date +%s%N); lat=$(awk "BEGIN{printf \"%.1f\", ($t1-$t0)/1e9}")
    echo "$label lat=${lat}s" >> "$PROBE/latencies.txt"
}
probe_openai tl-off        ',"thinking_level":"off"'
probe_openai tl-low        ',"thinking_level":"low"'
probe_openai tl-high       ',"thinking_level":"high"'
probe_openai tl-xhigh      ',"thinking_level":"xhigh"'
probe_openai tl-invalid    ',"thinking_level":"medium"'   # valore non valido -> fallback
probe_openai th-false      ',"thinking":false'            # backward-compat booleano
probe_openai th-true       ',"thinking":true'             # backward-compat booleano
probe_openai no-params     ''                             # default
probe_anthropic ant-disabled ',"thinking":{"type":"disabled"}'
probe_anthropic ant-budget4000 ',"thinking":{"type":"enabled","budget_tokens":4000}'
probe_anthropic ant-default  ''
python3 -I - "$PROBE" <<'PYEOF' | tee "$PROBE/probe.txt"
import json, sys, os
probe = sys.argv[1]
print("# prompt: 'Spiega perche il cielo e azzurro in massimo cinque frasi. Poi indica quante stelle ha il sistema solare.'")
print("# schema identico a v011-update-20261222/05b-thinking-probe/probe.txt: lat / reasoning_chars / content_chars / completion_tokens / finish")
lat = {}
lf = os.path.join(probe, "latencies.txt")
if os.path.exists(lf):
    for line in open(lf):
        p = line.split()
        if len(p) >= 2:
            lat[p[0]] = p[1].removeprefix("lat=").removesuffix("s")
for f in sorted(os.listdir(probe)):
    if not f.startswith("response-") or not f.endswith(".json"):
        continue
    label = f[len("response-"):-len(".json")]
    try:
        r = json.load(open(os.path.join(probe, f)))
    except Exception as e:
        print(f"{label}\tPARSE_ERROR\t{e}"); continue
    if "choices" in r:  # openai
        m = r["choices"][0]["message"]
        reasoning = m.get("reasoning_content") or ""
        content = m.get("content") or ""
        ct = r.get("usage", {}).get("completion_tokens", -1)
        fin = r["choices"][0].get("finish_reason", "?")
        print(f"{label}\tlat={lat.get(label,'?')}s\treasoning_chars={len(reasoning)}\tcontent_chars={len(content)}\tcompletion_tokens={ct}\tfinish={fin}")
    elif "content" in r:  # anthropic
        thinking = sum(len(b.get("thinking", "")) for b in r["content"] if b.get("type") == "thinking")
        text = sum(len(b.get("text", "")) for b in r["content"] if b.get("type") == "text")
        blocks = "+".join(b.get("type", "?") for b in r["content"])
        ot = r.get("usage", {}).get("output_tokens", -1)
        stop = r.get("stop_reason", "?")
        print(f"{label}\tlat={lat.get(label,'?')}s\treasoning_chars={thinking}\tcontent_chars={text}\tblocks={blocks}\toutput_tokens={ot}\tstop={stop}")
    else:
        print(f"{label}\tUNEXPECTED_SHAPE\t{json.dumps(r)[:200]}")
PYEOF

# ---------------------------------------------------------------- 7. bench regressione
stage 7 "bench single-stream regressione vs V011/D00 (greedy T=0 seed 42, mediana n=3)"
cd /home/odino/git/pico-qwen4-exp
python3 -I exp/bench_suite.py --base-url http://127.0.0.1:8000 \
    --candidate V012 --out "$R/07-bench-single" --sections single --replicates 3 \
    > "$R/07-bench.log" 2>&1
echo "bench rc=$?" | tee "$R/07-bench-rc.txt"
cd "$ROOT"

# ---------------------------------------------------------------- 8. verifica finale
stage 8 "verifica finale produzione"
{
    echo "--- /v1/models ---"
    curl -s http://127.0.0.1:8000/v1/models -H "Authorization: Bearer $PICO_API_KEY"
    echo; echo "--- docker ps ---"
    docker ps --filter name=pico-qwen4 --format '{{.Names}} | {{.Status}} | {{.Image}} | {{.Ports}}'
    echo "--- engine log (tail) ---"
    docker logs pico-qwen4 --tail 6 2>&1
} | tee "$R/08-final-verify.txt"

echo
echo "DRIVE COMPLETE $(date -u +%FT%TZ)"