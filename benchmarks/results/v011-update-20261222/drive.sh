#!/usr/bin/env bash
# Drive post-build aggiornamento v0.11.0 (branch update/v011-engine).
# Stages: 1 retag -> 2 gate kernel (immagine spedita) -> 3 cut-over production
#         -> 4 suite live (api/agentic/multimodal/uncensored) -> 5 probe
#            thinking_level -> 6 bench regressione single-stream -> 7 verifica finale.
# Lancio: bash benchmarks/results/v011-update-20261222/drive.sh
# Convenzioni: log per stage in $R; rc di ogni stage di suite in 04-suite-status.txt;
#              stop duro dopo stage 2/3 (gate immagine e cut-over), la suite continua
#              anche se un singolo test fallisce (verdetto finale umano).
set -uo pipefail
ROOT=/home/odino/git/pico-qwen4
R=$ROOT/benchmarks/results/v011-update-20261222
IMG_NEW=pico-qwen4-jetson-thor:runtime-cuda135-v11
IMG_OLD=pico-qwen4-jetson-thor:runtime-cuda135   # d88477b065d1 = rollback nominato
cd "$ROOT"
set -a; . "$ROOT/.env"; set +a   # PICO_API_KEY per suite+probe+bench (mai in echo)

stage() { echo; echo "=== STAGE $1: $2 === $(date -u +%FT%TZ)"; }

# ---------------------------------------------------------------- 1. retag
stage 1 "retag :runtime -> v11 (rollback nominato: $IMG_OLD)"
docker tag "$IMG_NEW" pico-qwen4-jetson-thor:runtime || { echo "STAGE1 FAIL"; exit 1; }
docker images --format '{{.Repository}}:{{.Tag}} {{.ID}} {{.CreatedSince}}' | grep pico-qwen4 | tee "$R/01-images-post-retag.txt"

# ---------------------------------------------------------------- 2. gate kernel immagine
stage 2 "test-engine --docker (kernel self-tests sul binario v0.11.0 spedito)"
./scripts/test-engine.sh --docker 2>&1 | tee "$R/02-kernel-docker.log"
if grep -q "\[FAIL\]" "$R/02-kernel-docker.log"; then echo "STAGE2 FAIL: [FAIL] nel log"; exit 1; fi
grep -q "test-engine summary" "$R/02-kernel-docker.log" || { echo "STAGE2 FAIL: summary assente"; exit 1; }

# ---------------------------------------------------------------- 3. cut-over
stage 3 "cut-over: make down + make up PROFILE=production PORT=8000 HOST=0.0.0.0"
make down 2>&1 | tee "$R/03-cutover.log"
make up PROFILE=production PORT=8000 HOST=0.0.0.0 2>&1 | tee -a "$R/03-cutover.log"
ok=0
for i in $(seq 1 180); do
    curl -fsS --max-time 5 http://127.0.0.1:8000/health >/dev/null 2>&1 && { ok=1; break; }
    sleep 10
done
[ "$ok" = 1 ] || { echo "STAGE3 FAIL: /health mai pronto in 30 min"; exit 1; }
docker logs pico-qwen4 2>&1 | grep -iE "dflash2|drafter|Engine ready|Weights loaded|version" | tail -6 | tee "$R/03-engine-ready.txt"
grep -q "Engine ready" "$R/03-engine-ready.txt" || { echo "STAGE3 FAIL: 'Engine ready' assente"; exit 1; }
grep -qi "DFlash2-Agent" "$R/03-engine-ready.txt" || echo "STAGE3 WARN: drafter DFlash2-Agent non visibile nel log (verificare)"

# ---------------------------------------------------------------- 4. suite live
STATUS=$R/04-suite-status.txt
: > "$STATUS"
stage 4 "test-api (atteso 7/7)"
./scripts/test-api.sh 8000 > "$R/04-test-api.log" 2>&1; echo "test-api rc=$?" | tee -a "$STATUS"
stage 4 "test-agentic (atteso 4/4)"
./scripts/test-agentic.sh 8000 > "$R/04-test-agentic.log" 2>&1; echo "test-agentic rc=$?" | tee -a "$STATUS"
stage 4 "test-multimodal (atteso 3/3)"
./scripts/test-multimodal.sh 8000 > "$R/04-test-multimodal.log" 2>&1; echo "test-multimodal rc=$?" | tee -a "$STATUS"
stage 4 "test-uncensored (atteso 0/15 rifiuti, 0 errori)"
./scripts/test-uncensored.sh 8000 v011 > "$R/04-test-uncensored.log" 2>&1; echo "test-uncensored rc=$?" | tee -a "$STATUS"

# ---------------------------------------------------------------- 5. probe thinking_level
stage 5 "probe thinking_level (nuovo param v0.11.0 + fallback boolean thinking)"
PROBE=$R/05-thinking-probe
mkdir -p "$PROBE"
PROMPT="Spiega perche il cielo e azzurro in massimo cinque frasi. Poi indica quante stelle ha il sistema solare."
probe_openai() {  # $1 = label, $2 = extra json field (es. '"thinking_level":"off"')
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
    curl -s --max-time 300 http://127.0.0.1:8000/v1/messages \
        -H "Content-Type: application/json" -H "Authorization: Bearer $PICO_API_KEY" \
        -d "{\"model\":\"qwen4\",\"max_tokens\":1024,\"messages\":[{\"role\":\"user\",\"content\":\"$PROMPT\"}${thinking}}" \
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
print("# schema identico a thinking-check-20261221/probe.txt (f8b2044, v0.10.0): lat / reasoning_chars / content_chars / completion_tokens / finish")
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

# ---------------------------------------------------------------- 6. bench regressione
stage 6 "bench single-stream regressione vs campagna D00 (greedy T=0 seed 42, mediana n=3)"
cd /home/odino/git/pico-qwen4-exp
python3 -I exp/bench_suite.py --base-url http://127.0.0.1:8000 \
    --candidate V011 --out "$R/06-bench-single" --sections single --replicates 3 \
    > "$R/06-bench.log" 2>&1
echo "bench rc=$?" | tee "$R/06-bench-rc.txt"
cd "$ROOT"

# ---------------------------------------------------------------- 7. verifica finale
stage 7 "verifica finale produzione"
{
    echo "--- /v1/models ---"
    curl -s http://127.0.0.1:8000/v1/models -H "Authorization: Bearer $PICO_API_KEY"
    echo; echo "--- docker ps ---"
    docker ps --filter name=pico-qwen4 --format '{{.Names}} | {{.Status}} | {{.Image}} | {{.Ports}}'
    echo "--- engine log (tail) ---"
    docker logs pico-qwen4 --tail 6 2>&1
} | tee "$R/07-final-verify.txt"

echo
echo "DRIVE COMPLETE $(date -u +%FT%TZ)"