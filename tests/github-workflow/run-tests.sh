#!/usr/bin/env bash
# run-tests.sh — test automatizzati del GitHub Agentic Workflow (§14 del protocollo).
#
# Usano un mock di `gh` (tests/github-workflow/bin/gh) e uno stato isolato per
# caso: le issue reali del repository NON vengono modificate.
# Coprono i 16 casi richiesti più 3 bonus (dipendenze Tnn, epic completa,
# idempotenza di labels-init).
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GH_MOCK="$HERE/bin/gh"
GHWSH="$ROOT/scripts/github-workflow/ghw.sh"

PASS=0; FAIL=0; FAILURES=()

# ---------------------------------------------------------------------------
# Infrastruttura
# ---------------------------------------------------------------------------
setup() {
  D="$(mktemp -d /tmp/ghw-test.XXXXXX)"
  export GHW_MOCK_DIR="$D"
  export GHW_STATE_DIR="$D/state"
  : > "$D/comments.jsonl"
  rm -f "$D/fail"
  cat > "$D/state.json" <<'JSON'
{
  "repo": "acme/mock-repo",
  "labels": [
    {"name":"ai:planned","color":"8957E5"},
    {"name":"ai:ready","color":"0075CA"},
    {"name":"ai:in-progress","color":"D29922"},
    {"name":"ai:completed","color":"2DA44E"},
    {"name":"ai:blocked","color":"D73A4A"},
    {"name":"ai:rework","color":"D29922"},
    {"name":"bug","color":"d73a4a"}
  ],
  "subissues": [],
  "issues": [
    {"number":1,"title":"[EPIC] Epic demo","state":"OPEN","url":"https://github.com/acme/mock-repo/issues/1",
     "labels":[{"name":"ai:planned"}],
     "body":"## Subtask\n- [ ] #2 — T01 Naming (P0)\n- [ ] #3 — T02 Build (P0; T01)\n"},
    {"number":2,"title":"[T01] Naming","state":"OPEN","url":"https://github.com/acme/mock-repo/issues/2",
     "labels":[{"name":"ai:planned"}],
     "body":"Epic: #1\n## Dipendenze\n(nessuna)\n## Criteri di accettazione\n- [x] ok\n"},
    {"number":3,"title":"[T02] Build","state":"OPEN","url":"https://github.com/acme/mock-repo/issues/3",
     "labels":[{"name":"ai:planned"}],
     "body":"Epic: #1\n## Dipendenze\nT01 (vedere mappa nell'Epic).\n## Criteri di accettazione\n- [x] ok\n"},
    {"number":5,"title":"Task standalone","state":"OPEN","url":"https://github.com/acme/mock-repo/issues/5",
     "labels":[{"name":"ai:ready"}],
     "body":"## Criteri di accettazione\n- [x] ok\n"},
    {"number":6,"title":"Task con dipendenze #5","state":"OPEN","url":"https://github.com/acme/mock-repo/issues/6",
     "labels":[{"name":"ai:ready"}],
     "body":"## Dipendenze\n#5\n## Criteri di accettazione\n- [x] ok\n"}
  ]
}
JSON
}

run() { GHW_GH="$GH_MOCK" "$GHWSH" "$@"; }

set_labels() { jq --argjson n "$1" --argjson l "$2" '(.issues[] | select(.number==$n) | .labels) = $l' "$D/state.json" > "$D/.t" && mv "$D/.t" "$D/state.json"; }
set_state()  { jq --argjson n "$1" --arg s "$2" '(.issues[] | select(.number==$n) | .state) = $s' "$D/state.json" > "$D/.t" && mv "$D/.t" "$D/state.json"; }
set_body()   { jq --argjson n "$1" --arg b "$2" '(.issues[] | select(.number==$n) | .body) = $b' "$D/state.json" > "$D/.t" && mv "$D/.t" "$D/state.json"; }
labels_of()  { jq -r --argjson n "$1" '.issues[] | select(.number==$n) | [.labels[].name] | join(",")' "$D/state.json"; }
state_of()   { jq -r --argjson n "$1" '.issues[] | select(.number==$n) | .state' "$D/state.json"; }
color_of()   { jq -r --arg n "$1" '.labels[] | select(.name==$n) | .color' "$D/state.json" | head -1; }
last_comment() { jq -rs --argjson n "$1" '[.[] | select(.issue==$n)] | last | .body // ""' "$D/comments.jsonl" 2>/dev/null || true; }

chk()  { # nome rc-atteso rc-ottento
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); FAILURES+=("$1 (rc atteso $2, ottenuto $3)"); echo "    FAIL: $1 — rc atteso $2, ottenuto $3"; fi
}
has()  { # nome ago haystack
  if grep -qF -- "$2" <<<"$3"; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); FAILURES+=("$1 (manca '$2')"); echo "    FAIL: $1 — manca '$2'"; fi
}
eq()   { # nome atteso ottenutosi
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); FAILURES+=("$1 (atteso '$2', ottenuto '$3')"); echo "    FAIL: $1 — atteso '$2', ottenuto '$3'"; fi
}

# ---------------------------------------------------------------------------
# I 16 casi del protocollo (§14) + 3 bonus
# ---------------------------------------------------------------------------

case01_planned_negata() {
  echo "case 01 — issue ai:planned: esecuzione negata"
  setup
  set_labels 5 '[{"name":"ai:planned"}]'
  out=$(run gate 5 2>&1); rc=$?
  chk "gate rc" 2 "$rc"; has "gate motivo" "ai:planned" "$out"
  out=$(run start 5 --agent a1 2>&1); rc=$?
  chk "start rc" 2 "$rc"
  eq "label invariata" "ai:planned" "$(labels_of 5)"
}

case02_senza_label() {
  echo "case 02 — issue senza label: esecuzione negata"
  setup
  set_labels 5 '[]'
  out=$(run gate 5 2>&1); rc=$?
  chk "gate rc" 2 "$rc"; has "gate motivo" "senza label" "$out"
}

case03_ready_autorizzata() {
  echo "case 03 — issue ai:ready: esecuzione autorizzata"
  setup
  out=$(run start 5 --agent a1 --branch feat/x 2>&1); rc=$?
  chk "start rc" 0 "$rc"; has "esito" "START: OK" "$out"
  eq "label finale" "ai:in-progress" "$(labels_of 5)"
  c=$(last_comment 5)
  has "commento agente" "a1" "$c"; has "commento branch" "feat/x" "$c"; has "commento tipo" "ghw/start" "$c"
}

case04_secondo_avvio() {
  echo "case 04 — issue ai:in-progress: secondo avvio negato"
  setup
  out=$(run start 5 --agent a1 2>&1); rc=$?
  chk "primo start rc" 0 "$rc"
  out=$(run start 5 --agent a2 2>&1); rc=$?
  chk "secondo start rc" 2 "$rc"; has "motivo" "già in esecuzione" "$out"
  eq "label invariata" "ai:in-progress" "$(labels_of 5)"
}

case05_stati_incompatibili() {
  echo "case 05 — issue con stati incompatibili: esecuzione negata"
  setup
  set_labels 5 '[{"name":"ai:ready"},{"name":"ai:blocked"}]'
  out=$(run gate 5 2>&1); rc=$?
  chk "gate rc" 2 "$rc"; has "motivo" "più label ai:*" "$out"
}

case06_dipendenze_incomplete() {
  echo "case 06 — issue con dipendenze incomplete: esecuzione negata"
  setup
  set_labels 5 '[{"name":"ai:planned"}]'
  out=$(run gate 6 2>&1); rc=$?
  chk "gate rc" 2 "$rc"; has "motivo dep" "#5" "$out"; has "motivo stato" "ai:planned" "$out"
  set_labels 5 '[{"name":"ai:completed"}]'
  out=$(run gate 6 2>&1); rc=$?
  chk "gate dopo dep sodisfatta rc" 0 "$rc"; has "esito" "GATE: OK" "$out"
}

case07_chiusa() {
  echo "case 07 — issue chiusa: esecuzione negata"
  setup
  set_state 5 CLOSED
  out=$(run gate 5 2>&1); rc=$?
  chk "gate rc" 2 "$rc"; has "motivo" "non aperta" "$out"
}

case08_complete_test_falliti() {
  echo "case 08 — completamento con test falliti: transizione negata"
  setup
  out=$(run start 5 --agent a1 --branch b 2>&1); rc=$?
  chk "start rc" 0 "$rc"
  out=$(run complete 5 --tests fail --summary s --commit c --agent a1 2>&1); rc=$?
  chk "complete rc" 2 "$rc"; has "motivo" "test previsti non superati" "$out"
  eq "label invariata" "ai:in-progress" "$(labels_of 5)"
  out=$(run complete 5 --summary s --commit c --agent a1 2>&1); rc=$?
  chk "complete senza --tests rc" 2 "$rc"
}

case09_complete_corretto() {
  echo "case 09 — completamento corretto: ai:completed"
  setup
  out=$(run start 5 --agent a1 --branch feat/x 2>&1); rc=$?
  chk "start rc" 0 "$rc"
  out=$(run complete 5 --tests ok --summary "implementata X" --commit deadbee --report reports/r.md --agent a1 2>&1); rc=$?
  chk "complete rc" 0 "$rc"; has "esito" "COMPLETE: OK" "$out"
  eq "label finale" "ai:completed" "$(labels_of 5)"
  eq "issue NON chiusa" "OPEN" "$(state_of 5)"
  c=$(last_comment 5)
  has "commento sintesi" "implementata X" "$c"; has "commento commit" "deadbee" "$c"; has "commento report" "reports/r.md" "$c"
}

case10_verify_positiva() {
  echo "case 10 — verifica positiva: ai:verified"
  setup
  run start 5 --agent a2 --branch b >/dev/null 2>&1
  run complete 5 --tests ok --summary s --commit c --agent a2 >/dev/null 2>&1
  out=$(run verify 5 --pass --agent a2 2>&1); rc=$?
  chk "verificatore=implementatore negata rc" 2 "$rc"; has "motivo" "coincide" "$out"
  out=$(run verify 5 --pass --agent v1 2>&1); rc=$?
  chk "verify rc" 0 "$rc"; has "esito" "VERIFY: OK" "$out"
  eq "label finale" "ai:verified" "$(labels_of 5)"
  c=$(last_comment 5); has "commento esito" "PASS" "$c"; has "commento verificatore" "v1" "$c"
}

case11_verify_negativa() {
  echo "case 11 — verifica negativa: ai:rework"
  setup
  run start 5 --agent a1 --branch b >/dev/null 2>&1
  run complete 5 --tests ok --summary s --commit c --agent a1 >/dev/null 2>&1
  out=$(run verify 5 --fail --agent v1 --notes "regressione su X" 2>&1); rc=$?
  chk "verify rc" 0 "$rc"
  eq "label finale" "ai:rework" "$(labels_of 5)"
  c=$(last_comment 5); has "commento note" "regressione su X" "$c"; has "commento esito" "FAIL" "$c"
}

case12_github_irraggiungibile() {
  echo "case 12 — GitHub non raggiungibile: esecuzione negata"
  setup
  echo unreachable > "$D/fail"
  out=$(run gate 5 2>&1); rc=$?
  chk "gate rc" 2 "$rc"; has "motivo" "non raggiungibile" "$out"
  out=$(run start 5 --agent a1 2>&1); rc=$?
  chk "start rc" 2 "$rc"
  eq "label invariata" "ai:ready" "$(labels_of 5)"
}

case13_label_update_fallito() {
  echo "case 13 — aggiornamento label fallito: esecuzione negata (+ riconciliazione)"
  setup
  echo edit > "$D/fail"
  out=$(run start 5 --agent a1 2>&1); rc=$?
  chk "start rc" 3 "$rc"; has "motivo" "aggiornamento label fallito" "$out"
  eq "label invariata" "ai:ready" "$(labels_of 5)"
  has "registro pending" "pending" "$(cat "$GHW_STATE_DIR/journal.log")"
  rm -f "$D/fail"
  out=$(run reconcile 2>&1); rc=$?
  chk "reconcile rc" 0 "$rc"; has "reconcile applicata" "applicate=1" "$out"
  eq "label riconciliata" "ai:in-progress" "$(labels_of 5)"
}

case14_label_estranne() {
  echo "case 14 — preservazione delle label non appartenenti al workflow"
  setup
  set_labels 5 '[{"name":"bug"},{"name":"p0"},{"name":"ai:ready"}]'
  out=$(run start 5 --agent a1 2>&1); rc=$?
  chk "start rc" 0 "$rc"
  eq "label preservate" "bug,p0,ai:in-progress" "$(labels_of 5)"
}

case15_epic_incompleta() {
  echo "case 15 — epic con subtask incompleti: completamento negato"
  setup
  set_labels 2 '[{"name":"ai:completed"}]'
  out=$(run epic-check 1 2>&1); rc=$?
  chk "epic-check rc" 1 "$rc"; has "motivo" "#3" "$out"
  run approve 1 --by xcesco >/dev/null 2>&1
  run start 1 --agent orch --branch main >/dev/null 2>&1
  out=$(run complete 1 --tests ok --summary s --commit c --agent orch 2>&1); rc=$?
  chk "complete epic rc" 2 "$rc"; has "motivo" "subtask incompleti" "$out"
  eq "label epic invariata" "ai:in-progress" "$(labels_of 1)"
}

case16_concorrenza() {
  echo "case 16 — tentativi concorrenti di avvio della stessa issue"
  setup
  out=$(run lock-acquire 5 --agent X 2>&1); rc=$?
  chk "lock-acquire rc" 0 "$rc"
  out=$(run start 5 --agent Y 2>&1); rc=$?
  chk "start con lock held rc" 2 "$rc"; has "motivo lock" "lock attiva" "$out"
  run lock-release 5 >/dev/null 2>&1
  out=$(run start 5 --agent a1 2>&1); rc=$?
  chk "start dopo lock rc" 0 "$rc"
  out=$(run start 5 --agent a2 2>&1); rc=$?
  chk "secondo start rc" 2 "$rc"; has "motivo" "già in esecuzione" "$out"
}

# --- bonus -----------------------------------------------------------------

case17_dipendenze_tnn() {
  echo "case 17 (bonus) — dipendenze via riferimenti Tnn risolti dalla mappa"
  setup
  set_labels 3 '[{"name":"ai:ready"}]'
  out=$(run gate 3 2>&1); rc=$?
  chk "gate con dep NO rc" 2 "$rc"; has "motivo" "#2" "$out"
  set_labels 2 '[{"name":"ai:completed"}]'
  out=$(run gate 3 2>&1); rc=$?
  chk "gate con dep OK rc" 0 "$rc"; has "esito" "GATE: OK" "$out"
  set_body 3 "Epic: #1
## Dipendenze
T99 (inesistente).
## Criteri di accettazione
- [x] ok"
  out=$(run gate 3 2>&1); rc=$?
  chk "gate con dep non risolta rc" 2 "$rc"; has "motivo" "non risolta" "$out"
}

case18_epic_completa() {
  echo "case 18 (bonus) — epic completa: epic-check OK e completamento end-to-end"
  setup
  set_labels 2 '[{"name":"ai:completed"}]'
  set_labels 3 '[{"name":"ai:verified"}]'
  out=$(run epic-check 1 2>&1); rc=$?
  chk "epic-check rc" 0 "$rc"; has "esito" "EPIC-CHECK: OK" "$out"
  run approve 1 --by xcesco >/dev/null 2>&1
  eq "epic approvata" "ai:ready" "$(labels_of 1)"
  out=$(run start 1 --agent orch --branch main 2>&1); rc=$?
  chk "start epic rc" 0 "$rc"
  out=$(run complete 1 --tests ok --summary "integrazione finale" --commit abc123 --agent orch 2>&1); rc=$?
  chk "complete epic rc" 0 "$rc"
  eq "label epic finale" "ai:completed" "$(labels_of 1)"
}

case19_labels_init() {
  echo "case 19 (bonus) — labels-init: allinea colori, crea mancanti, idempotente"
  setup
  # stato base: ai:rework col colore sbagliato (D29922), ai:verified mancante
  out=$(run labels-init 2>&1); rc=$?
  chk "labels-init rc" 0 "$rc"
  has "riepilogo" "create=1" "$out"; has "riepilogo" "colore-allineato=1" "$out"; has "riepilogo" "già-ok=5" "$out"
  eq "ai:verified creata" "006B36" "$(color_of ai:verified)"
  eq "ai:rework allineata" "E99695" "$(color_of ai:rework)"
  eq "label estranea intatta" "d73a4a" "$(color_of bug)"
  out=$(run labels-init 2>&1); rc=$?
  chk "seconda run rc" 0 "$rc"
  has "idempotente" "create=0" "$out"; has "idempotente" "colore-allineato=0" "$out"; has "idempotente" "già-ok=7" "$out"
}

# ---------------------------------------------------------------------------
case01_planned_negata
case02_senza_label
case03_ready_autorizzata
case04_secondo_avvio
case05_stati_incompatibili
case06_dipendenze_incomplete
case07_chiusa
case08_complete_test_falliti
case09_complete_corretto
case10_verify_positiva
case11_verify_negativa
case12_github_irraggiungibile
case13_label_update_fallito
case14_label_estranne
case15_epic_incompleta
case16_concorrenza
case17_dipendenze_tnn
case18_epic_completa
case19_labels_init

echo
echo "=============================================="
echo "github-workflow tests: PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -gt 0 ]; then
  printf '  - %s\n' "${FAILURES[@]}"
fi
echo "=============================================="
[ "$FAIL" -eq 0 ]