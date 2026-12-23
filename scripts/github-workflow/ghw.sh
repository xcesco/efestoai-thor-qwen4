#!/usr/bin/env bash
# ghw.sh — motore del GitHub Agentic Workflow.
#
# Governare il ciclo di vita delle GitHub Issues affidate ad agenti AI:
# label di stato ai:*, macchina a stati, gate fail-closed, transizioni con
# verifica su GitHub, commenti di registro, dipendenze, epic/subtask, lock
# anti-concorrenza, riconciliazione locale quando GitHub non è raggiungibile.
#
# Dipendenze: bash, gh CLI (autenticato), jq. Nessuna credenziale nel repo:
# gh usa la propria autenticazione. Override per i test: GHW_GH (binario gh),
# GHW_STATE_DIR (registro/lock), GHW_MOCK_DIR (solo mock gh).
#
# Uso: ./scripts/github-workflow/ghw.sh <comando> [argomenti]   (ghw.sh help)
set -euo pipefail

GHW="${GHW_GH:-gh}"
STATE_DIR="${GHW_STATE_DIR:-$(pwd)/.ghw}"
JOURNAL="$STATE_DIR/journal.log"
LOCKROOT="$STATE_DIR/locks"
mkdir -p "$STATE_DIR" "$LOCKROOT"

# ---------------------------------------------------------------------------
# Costanti del protocollo (§3 label, §4 transizioni)
# ---------------------------------------------------------------------------
LABEL_COLOR=(ai:planned=8957E5 ai:ready=0075CA ai:in-progress=D29922 ai:completed=2DA44E ai:verified=006B36 ai:blocked=D73A4A ai:rework=E99695)
LABEL_DESC=(
  "ai:planned=Pianificata, in attesa di approvazione"
  "ai:ready=Autorizzata per l'esecuzione"
  "ai:in-progress=In esecuzione"
  "ai:completed=Implementazione completata"
  "ai:verified=Verifica indipendente superata"
  "ai:blocked=Attività bloccata"
  "ai:rework=Attività da correggere"
)

REASON=""
fail() { REASON="$1"; return 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Transizioni consentite (§4).
allowed() { # $1=from $2=to
  case "$1 -> $2" in
    "ai:planned -> ai:ready"|\
    "ai:ready -> ai:in-progress"|\
    "ai:in-progress -> ai:completed"|\
    "ai:in-progress -> ai:blocked"|\
    "ai:completed -> ai:verified"|\
    "ai:completed -> ai:rework"|\
    "ai:rework -> ai:ready"|\
    "ai:blocked -> ai:ready") return 0 ;;
  esac
  return 1
}

# ---------------------------------------------------------------------------
# Livello GitHub (tutte le operazioni passano da gh; politica fail-closed)
# ---------------------------------------------------------------------------
repo_slug() {
  local out
  out=$("$GHW" repo view --json nameWithOwner 2>/dev/null) || { fail "GitHub non raggiungibile (repo view)"; return 1; }
  jq -r '.nameWithOwner' <<<"$out"
}

issue_json() { # $1 = numero issue -> JSON normalizzato {number,title,state,url,body,labels[]}
  local n="$1" out
  out=$("$GHW" issue view "$n" --json number,title,state,labels,body,url 2>/dev/null) || { fail "GitHub non raggiungibile (issue view #$n)"; return 1; }
  jq '{number,title,state,url,body,labels:[.labels[].name]}' <<<"$out"
}

status_of() { # $1 = labels JSON array -> "none" | "multiple" | <label>
  local n
  n=$(jq '[.[] | select(startswith("ai:"))] | length' <<<"$1")
  if [ "$n" -eq 0 ]; then echo "none"
  elif [ "$n" -gt 1 ]; then echo "multiple"
  else jq -r '.[] | select(startswith("ai:"))' <<<"$1"
  fi
}

# ---------------------------------------------------------------------------
# Dipendenze dichiarate (sezioni "## Dipendenze"/"## Dependencies"/"## Depends on").
# Token: #N, Tnn, intervalli (#N–#M, Tnn–Tmm). Riferimenti Tnn risolti via
# mappa: titoli "[Tnn]" delle issue + checklist dell'Epic ("#N … Tnn").
# ---------------------------------------------------------------------------
dep_section() { # $1 = body -> testo della sezione dipendenze
  awk '
    /^[[:space:]]*#+[[:space:]]/ {
      h = tolower($0)
      if (h ~ /dipendenze|dependencies|depends on|dipende da/) { inf = 1; next }
      inf = 0
    }
    inf { print }
  ' <<<"$1"
}

dep_tokens() { # $1 = testo sezione -> un token per riga (intervalli espansi)
  local tk p a b i
  grep -oE '#[0-9]+([-–]#?[0-9]+)?|[Tt][0-9]+([-–][Tt]?[0-9]+)?' <<<"$1" | while read -r tk; do
    if [[ "$tk" =~ ^([#Tt])([0-9]+)[-–]([#Tt]?)([0-9]+)$ ]]; then
      p="${BASH_REMATCH[1]}"; a=$((10#${BASH_REMATCH[2]})); b=$((10#${BASH_REMATCH[4]}))
      case "$p" in t|T) p="T" ;; esac
      for ((i=a; i<=b; i++)); do echo "$p$i"; done
    else
      echo "$tk"
    fi
  done
}

t_map() { # mappa Tnn->#N dai titoli "[Tnn]" di tutte le issue (righe "KEY=NUM")
  local out="" n t list
  list=$("$GHW" issue list --state all --limit 300 --json number,title 2>/dev/null) || { echo ""; return 0; }
  while IFS=$'\t' read -r n t; do
    if [[ "$t" =~ \[[Tt]([0-9]+)\] ]]; then
      out+="$((10#${BASH_REMATCH[1]}))=$n "
    fi
  done < <(jq -r '.[] | "\(.number)\t\(.title)"' <<<"$list")
  echo "${out% }"
}

epic_ref_of() { # $1 = body -> numero dell'Epic (riga "Epic: #N") o vuoto
  grep -oiE 'epic:[[:space:]]*#?[0-9]+' <<<"$1" | head -1 | grep -oE '[0-9]+' || true
}

checklist_pairs() { # $1 = body di un'Epic -> "Tnn=#N" dalla checklist ("- [ ] #N … Tnn …")
  local line n t out=""
  while read -r line; do
    n=$(grep -oE '#[0-9]+' <<<"$line" | head -1 | tr -d '#')
    t=$(grep -oE '[Tt][0-9]+' <<<"$line" | head -1 | grep -oE '[0-9]+' || true)
    if [ -n "$n" ] && [ -n "$t" ]; then out+="$((10#$t))=$n "; fi
  done < <(grep -E '^[[:space:]]*[-*][[:space:]]*\[[ xX]\]' <<<"$1" | grep -E '#[0-9]+')
  echo "${out% }"
}

resolve_deps() { # $1 = body -> numeri issue su stdout; oppure "ERR: …" + rc 1
  local body="$1" sec toks tmap epic ebody epmap t key v out=""
  sec=$(dep_section "$body")
  toks=$(dep_tokens "$sec")
  [ -z "$toks" ] && { echo ""; return 0; }
  tmap=$(t_map)
  epic=$(epic_ref_of "$body")
  epmap=""
  if [ -n "$epic" ]; then
    ebody=$(issue_json "$epic" 2>/dev/null | jq -r '.body' 2>/dev/null) || ebody=""
    epmap=$(checklist_pairs "$ebody")
  fi
  epmap="$epmap $(checklist_pairs "$body")"
  while read -r t; do
    [ -z "$t" ] && continue
    if [[ "$t" == \#* ]]; then
      out+="${t#\#} "
    else
      key=$((10#${t#[Tt]}))
      v=$(tr ' ' '\n' <<<"$tmap $epmap" | grep "^$key=" | head -1 | cut -d= -f2 || true)
      if [ -z "$v" ]; then
        echo "ERR:dipendenza non risolta: $t (nessun titolo [Tnn] né checklist Epic che la mappi)"
        return 1
      fi
      out+="$v "
    fi
  done <<<"$toks"
  echo "${out% }"
}

dep_satisfied() { # $1 = numero -> OK / OK(closed) / NO(<stato>) / ERR(git)
  local ij st state
  ij=$(issue_json "$1" 2>/dev/null) || { echo "ERR(git)"; return 0; }
  state=$(jq -r '.state' <<<"$ij")
  if [ "$state" = "CLOSED" ]; then echo "OK(closed)"; return 0; fi
  st=$(status_of "$(jq '.labels' <<<"$ij")")
  case "$st" in
    ai:completed|ai:verified) echo "OK" ;;
    *) echo "NO($st)" ;;
  esac
}

deps_report() { # $1=n $2=body -> righe per dipendenza; rc 1 con motivo nell'ultima riga
  local n="$1" body="$2" deps d line bad="" out=""
  deps=$(resolve_deps "$body") || true
  if [[ "$deps" == ERR:* ]]; then echo "${deps#ERR:}"; return 1; fi
  if [ -z "$deps" ]; then echo "(nessuna dipendenza dichiarata)"; return 0; fi
  for d in $deps; do
    line=$(dep_satisfied "$d")
    out+="  #$d: $line"$'\n'
    case "$line" in NO*|ERR*) bad+=" #$d($line)";; esac
  done
  printf '%s' "$out"
  if [ -n "$bad" ]; then echo "dipendenze incomplete:$bad"; return 1; fi
  return 0
}

# ---------------------------------------------------------------------------
# Lock: le label NON sono un lock atomico (§6) — lock esplicito per issue
# ---------------------------------------------------------------------------
lock_dir() { echo "$LOCKROOT/$1"; }
lock_holder() { cat "$(lock_dir "$1")/holder" 2>/dev/null || echo "?"; }
lock_acquire() { # $1=n $2=agent -> 0 se presa
  local d; d=$(lock_dir "$1")
  mkdir "$d" 2>/dev/null || return 1
  printf 'agent=%s\tpid=%s\tts=%s\n' "$2" "$$" "$(now)" > "$d/holder"
  return 0
}
lock_release() { rm -rf "$(lock_dir "$1")"; }

# ---------------------------------------------------------------------------
# Registro locale: fonte per la riconciliazione (§10)
# ---------------------------------------------------------------------------
jline() { # issue from to agent op status [detail]
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$(now)" "$1" "$2" "$3" "$4" "$5" "$6" "${7:-}" >> "$JOURNAL"
}

# ---------------------------------------------------------------------------
# Transizione validata + verifica su GitHub (§6.2)
# ---------------------------------------------------------------------------
do_transition() { # $1=n $2=from $3=to $4=agent $5=op
  local n="$1" from="$2" to="$3" agent="$4" op="$5" ij cur ij2 st2
  allowed "$from" "$to" || { fail "transizione non consentita: $from -> $to"; return 1; }
  ij=$(issue_json "$n") || { fail "GitHub non raggiungibile (issue view #$n)"; jline "$n" "$from" "$to" "$agent" "$op" pending "view-failed"; return 1; }
  cur=$(status_of "$(jq '.labels' <<<"$ij")")
  if [ "$cur" != "$from" ]; then
    jline "$n" "$from" "$to" "$agent" "$op" pending "state-mismatch:$cur"
    fail "stato corrente di #$n: $cur (atteso $from)"
    return 1
  fi
  if ! "$GHW" issue edit "$n" --remove-label "$from" --add-label "$to" >/dev/null 2>&1; then
    jline "$n" "$from" "$to" "$agent" "$op" pending "edit-failed"
    fail "aggiornamento label fallito su GitHub (#$n: $from -> $to)"
    return 1
  fi
  ij2=$(issue_json "$n") || { fail "verifica post-write impossibile (GitHub non raggiungibile)"; jline "$n" "$from" "$to" "$agent" "$op" pending "verify-failed"; return 1; }
  st2=$(status_of "$(jq '.labels' <<<"$ij2")")
  if [ "$st2" != "$to" ]; then
    jline "$n" "$from" "$to" "$agent" "$op" failed "not-recorded:$st2"
    fail "transizione non registrata su GitHub: #$n ha $st2 (attesa $to)"
    return 1
  fi
  jline "$n" "$from" "$to" "$agent" "$op" ok
  return 0
}

comment() { # $1=n $2=testo — best-effort: la label resta lo stato autorevole
  "$GHW" issue comment "$1" -b "$2" >/dev/null 2>&1 || true
}

verify_state() { # $1=n $2=atteso
  local ij st
  ij=$(issue_json "$1") || { fail "stato finale non verificabile (GitHub non raggiungibile)"; return 1; }
  st=$(status_of "$(jq '.labels' <<<"$ij")")
  [ "$st" = "$2" ] || { fail "stato finale inatteso: $st (atteso $2)"; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Subtask / Epic (§7, §8)
# ---------------------------------------------------------------------------
subtask_list() { # $1=n -> numeri su stdout; rc 1 + messaggio se GitHub non raggiungibile
  local n="$1" ij body slug out="" subs s
  ij=$(issue_json "$n") || { echo "GitHub non raggiungibile (issue view #$n)"; return 1; }
  body=$(jq -r '.body' <<<"$ij")
  out=$(grep -E '^[[:space:]]*[-*][[:space:]]*\[[ xX]\]' <<<"$body" | grep -oE '#[0-9]+' | tr -d '#' | sort -un | tr '\n' ' ')
  slug=$(repo_slug 2>/dev/null) || slug=""
  if [ -n "$slug" ]; then
    subs=$("$GHW" api "repos/$slug/issues/$n/sub_issues" --jq '.[].number' 2>/dev/null) || subs=""
    if [ -n "$subs" ]; then out+="$(tr '\n' ' ' <<<"$subs") "; fi
  fi
  for s in $out; do echo "$s"; done | sort -un | tr '\n' ' '
}

cmd_epic_check() { # $1=n -> rc 0 se tutti i subtask ≥ ai:completed/ai:verified (o chiusi)
  local n="$1" subs s ij st state pending="" msg
  subs=$(subtask_list "$n") || { echo "$subs"; return 1; }
  if [ -z "${subs// /}" ]; then
    echo "EPIC-CHECK: OK — #$n non referenzia subtask (condizione vacua)"
    return 0
  fi
  for s in $subs; do
    ij=$(issue_json "$s") || { msg="GitHub non raggiungibile (subtask #$s)"; echo "$msg"; return 1; }
    state=$(jq -r '.state' <<<"$ij")
    st=$(status_of "$(jq '.labels' <<<"$ij")")
    case "$state:$st" in
      CLOSED:*|*:ai:completed|*:ai:verified) : ;;
      *) pending+=" #$s($state/$st)";;
    esac
  done
  if [ -z "$pending" ]; then
    echo "EPIC-CHECK: OK — tutti i subtask di #$n sono ≥ ai:completed/ai:verified"
    return 0
  fi
  msg="epic #$n: subtask non completati:$pending"
  echo "$msg"
  return 1
}

# ---------------------------------------------------------------------------
# Gate (§5) — inderogabile, fail-closed
# ---------------------------------------------------------------------------
cmd_gate() { # $1=n
  local n="$1" ij state st deps_out
  ij=$(issue_json "$n") || { echo "GATE: NEGATA — GitHub non raggiungibile (issue view #$n)"; return 2; }
  state=$(jq -r '.state' <<<"$ij")
  if [ "$state" != "OPEN" ]; then echo "GATE: NEGATA — issue #$n non aperta ($state)"; return 2; fi
  st=$(status_of "$(jq '.labels' <<<"$ij")")
  case "$st" in
    multiple)       echo "GATE: NEGATA — #$n ha più label ai:* (stati incompatibili)"; return 2 ;;
    none)           echo "GATE: NEGATA — #$n senza label di stato ai:* (attesa ai:ready)"; return 2 ;;
    ai:planned)     echo "GATE: NEGATA — #$n in ai:planned (serve approvazione esplicita -> ai:ready)"; return 2 ;;
    ai:in-progress) echo "GATE: NEGATA — #$n già in esecuzione (ai:in-progress): secondo avvio negato"; return 2 ;;
    ai:completed|ai:verified|ai:blocked|ai:rework)
                    echo "GATE: NEGATA — #$n in $st (non eseguibile; attesa ai:ready)"; return 2 ;;
  esac
  if ! deps_out=$(deps_report "$n" "$(jq -r '.body' <<<"$ij")"); then
    echo "GATE: NEGATA — $(tail -1 <<<"$deps_out")"; return 2
  fi
  if [ -d "$(lock_dir "$n")" ]; then
    echo "GATE: NEGATA — lock attiva su #$n (holder: $(lock_holder "$n")): esecuzione già in corso"
    return 2
  fi
  echo "GATE: OK — #$n aperta, ai:ready, dipendenze soddisfatte, lock libera"
  echo "$deps_out"
  return 0
}

require_status() { # $1=n $2=atteso
  local ij st
  ij=$(issue_json "$1") || { fail "GitHub non raggiungibile (issue view #$1)"; return 1; }
  st=$(status_of "$(jq '.labels' <<<"$ij")")
  if [ "$st" != "$2" ]; then fail "stato di #$1: $st (atteso $2)"; return 1; fi
}

# ---------------------------------------------------------------------------
# Comandi di alto livello
# ---------------------------------------------------------------------------
cmd_start() {
  local n="" agent="" branch="" worktree="" epic="" gate_out
  while [ $# -gt 0 ]; do
    case "$1" in
      --agent) agent="$2"; shift 2 ;;
      --branch) branch="$2"; shift 2 ;;
      --worktree) worktree="$2"; shift 2 ;;
      --epic) epic="$2"; shift 2 ;;
      *) n="$1"; shift ;;
    esac
  done
  [ -n "$n" ] || { echo "uso: ghw.sh start <n> [--agent ID] [--branch X] [--worktree X] [--epic N]" >&2; return 2; }
  [ -n "$agent" ] || agent="${USER:-agent}@$(hostname -s 2>/dev/null || echo host)"
  epic=$(epic_ref_of "$(issue_json "$n" 2>/dev/null | jq -r '.body' 2>/dev/null)") || epic=""

  if ! gate_out=$(cmd_gate "$n"); then
    echo "$gate_out"
    return 2
  fi
  # esecuzioni concorrenti della stessa issue: la seconda si interrompe (§6)
  if ! lock_acquire "$n" "$agent"; then
    echo "START: NEGATA — avvio concorrente: lock di #$n già held da $(lock_holder "$n")"
    return 3
  fi
  if ! do_transition "$n" ai:ready ai:in-progress "$agent" start; then
    lock_release "$n"
    echo "START: NEGATA — $REASON"
    return 3
  fi
  comment "$n" "$(printf 'ghw/start — agente: %s | ts: %s | branch/worktree: %s | epic: %s\nGate superato (aperta, ai:ready, label unica, dipendenze ok, lock presa). Stato: ai:ready -> ai:in-progress.' \
    "$agent" "$(now)" "${branch:-${worktree:-n/d}}" "${epic:-n/d}")"
  if ! verify_state "$n" ai:in-progress; then
    echo "START: NEGATA — $REASON"
    return 4
  fi
  echo "$gate_out"
  echo "START: OK — #$n ai:in-progress (agente: $agent, branch/worktree: ${branch:-${worktree:-n/d}})"
}

cmd_complete() {
  local n="" agent="" tests="" summary="" commit="" branch="" report="" limitations="" tests_detail="" ec_out="" subs
  while [ $# -gt 0 ]; do
    case "$1" in
      --agent) agent="$2"; shift 2 ;;
      --tests) tests="$2"; shift 2 ;;
      --tests-detail) tests_detail="$2"; shift 2 ;;
      --summary) summary="$2"; shift 2 ;;
      --commit) commit="$2"; shift 2 ;;
      --branch) branch="$2"; shift 2 ;;
      --report) report="$2"; shift 2 ;;
      --limitations) limitations="$2"; shift 2 ;;
      *) n="$1"; shift ;;
    esac
  done
  [ -n "$n" ] || { echo "uso: ghw.sh complete <n> --tests ok|fail --summary T --commit SHA [--agent ID] [--branch X] [--report P] [--limitations T]" >&2; return 2; }
  [ -n "$agent" ] || agent="${USER:-agent}@$(hostname -s 2>/dev/null || echo host)"
  if ! require_status "$n" ai:in-progress; then echo "COMPLETE: NEGATA — $REASON"; return 2; fi
  if [ "$tests" != "ok" ]; then
    echo "COMPLETE: NEGATA — test previsti non superati (esito dichiarato: ${tests:-assente}); transizione negata"
    return 2
  fi
  if [ -z "$summary" ]; then echo "COMPLETE: NEGATA — --summary obbligatorio (report sintetico)"; return 2; fi
  if [ -z "$commit" ]; then echo "COMPLETE: NEGATA — --commit obbligatorio (modifiche registrate nel repo locale)"; return 2; fi
  subs=$(subtask_list "$n") || { echo "COMPLETE: NEGATA — $subs"; return 2; }
  if [ -n "${subs// /}" ]; then
    if ! ec_out=$(cmd_epic_check "$n"); then
      echo "COMPLETE: NEGATA — epic con subtask incompleti"
      echo "$ec_out"
      return 2
    fi
  fi
  if ! do_transition "$n" ai:in-progress ai:completed "$agent" complete; then
    echo "COMPLETE: NEGATA — $REASON"; return 3
  fi
  comment "$n" "$(printf 'ghw/complete — agente: %s | ts: %s\nSintesi: %s\nBranch/commit: %s/%s\nTest eseguiti: %s => OK\nRisultati: criteri di accettazione soddisfatti, nessun errore bloccante.\nLimitazioni: %s\nReport: %s' \
    "$agent" "$(now)" "$summary" "${branch:-n/d}" "$commit" "${tests_detail:-suite previste}" "${limitations:-nessuna dichiarata}" "${report:-n/d}")"
  if ! verify_state "$n" ai:completed; then echo "COMPLETE: NEGATA — $REASON"; return 4; fi
  lock_release "$n"
  echo "COMPLETE: OK — #$n ai:completed (issue NON chiusa: la chiusura è operazione separata e autorizzata)"
}

cmd_verify() {
  local n="" agent="" pass="" failmode="" notes="" report="" impl to op
  while [ $# -gt 0 ]; do
    case "$1" in
      --pass) pass=1; shift ;;
      --fail) failmode=1; shift ;;
      --agent) agent="$2"; shift 2 ;;
      --notes) notes="$2"; shift 2 ;;
      --report) report="$2"; shift 2 ;;
      *) n="$1"; shift ;;
    esac
  done
  [ -n "$n" ] || { echo "uso: ghw.sh verify <n> --pass|--fail --agent ID [--notes T] [--report P]" >&2; return 2; }
  [ -n "$agent" ] || { echo "VERIFY: NEGATA — --agent obbligatorio (verificatore diverso dall'implementatore)" >&2; return 2; }
  if [ -n "$pass" ] && [ -n "$failmode" ]; then echo "VERIFY: NEGATA — --pass e --fail mutually esclusivi" >&2; return 2; fi
  if [ -z "$pass" ] && [ -z "$failmode" ]; then echo "VERIFY: NEGATA — indicare --pass o --fail" >&2; return 2; fi
  if ! require_status "$n" ai:completed; then echo "VERIFY: NEGATA — $REASON"; return 2; fi
  # verificatore diverso da chi ha implementato (registro locale)
  impl=$(awk -F'\t' -v n="$n" '$2==n && $6=="complete" && $7=="ok" {a=$5} END{print a}' "$JOURNAL" 2>/dev/null || true)
  if [ -n "$impl" ] && [ "$impl" = "$agent" ]; then
    echo "VERIFY: NEGATA — verificatore ($agent) coincide con l'implementatore: serve un agente differente"
    return 2
  fi
  to=ai:verified; op=verify-pass
  if [ -n "$failmode" ]; then to=ai:rework; op=verify-fail; fi
  if ! do_transition "$n" ai:completed "$to" "$agent" "$op"; then
    echo "VERIFY: NEGATA — $REASON"; return 3
  fi
  comment "$n" "$(printf 'ghw/%s — verificatore: %s | ts: %s\nEsito: %s\nNote: %s\nReport indipendente: %s' \
    "$op" "$agent" "$(now)" "$([ -n "$pass" ] && echo PASS || echo FAIL)" "${notes:-nessuna anomalia dichiarata}" "${report:-n/d}")"
  if ! verify_state "$n" "$to"; then echo "VERIFY: NEGATA — $REASON"; return 4; fi
  echo "VERIFY: OK — #$n $to (verificatore: $agent)"
}

cmd_block() {
  local n="" agent="" reason="" partial="" resume=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --agent) agent="$2"; shift 2 ;;
      --reason) reason="$2"; shift 2 ;;
      --partial) partial="$2"; shift 2 ;;
      --resume) resume="$2"; shift 2 ;;
      *) n="$1"; shift ;;
    esac
  done
  [ -n "$n" ] || { echo "uso: ghw.sh block <n> --reason T [--agent ID] [--partial T] [--resume T]" >&2; return 2; }
  [ -n "$agent" ] || agent="${USER:-agent}@$(hostname -s 2>/dev/null || echo host)"
  [ -n "$reason" ] || { echo "BLOCK: NEGATA — --reason obbligatorio"; return 2; }
  if ! require_status "$n" ai:in-progress; then echo "BLOCK: NEGATA — $REASON"; return 2; fi
  if ! do_transition "$n" ai:in-progress ai:blocked "$agent" block; then
    echo "BLOCK: NEGATA — $REASON (informazioni conserve nel registro locale per la riconciliazione)"
    return 3
  fi
  comment "$n" "$(printf 'ghw/block — agente: %s | ts: %s\nMotivo del blocco: %s\nRisultati parziali conservati: %s\nRipresa quando: %s\n(La ripresa non è automatica: serve una nuova autorizzazione -> ai:ready.)' \
    "$agent" "$(now)" "$reason" "${partial:-n/d}" "${resume:-da definire}")"
  verify_state "$n" ai:blocked || true
  lock_release "$n"
  echo "BLOCK: OK — #$n ai:blocked (ripresa solo dopo nuova autorizzazione)"
}

cmd_approve() {
  local n="" by="" notes="" ij st impl
  while [ $# -gt 0 ]; do
    case "$1" in
      --by) by="$2"; shift 2 ;;
      --notes) notes="$2"; shift 2 ;;
      *) n="$1"; shift ;;
    esac
  done
  [ -n "$n" ] || { echo "uso: ghw.sh approve <n> --by ID [--notes T]" >&2; return 2; }
  [ -n "$by" ] || { echo "APPROVE: NEGATA — --by obbligatorio (approvazione esplicita di utente/supervisore; nessun agente si autoapprova)" >&2; return 2; }
  ij=$(issue_json "$n") || { echo "APPROVE: NEGATA — GitHub non raggiungibile (issue view #$n)"; return 2; }
  st=$(status_of "$(jq '.labels' <<<"$ij")")
  case "$st" in
    ai:planned|ai:rework|ai:blocked) : ;;
    *) echo "APPROVE: NEGATA — #$n in $st: approvabile solo da ai:planned/ai:rework/ai:blocked" >&2; return 2 ;;
  esac
  # nessuna autoapprovazione: l'approvatore non può essere l'implementatore registrato
  impl=$(awk -F'\t' -v n="$n" '$2==n && ($6=="start"||$6=="complete") && $7=="ok" {a=$5} END{print a}' "$JOURNAL" 2>/dev/null || true)
  if [ -n "$impl" ] && [ "$impl" = "$by" ]; then
    echo "APPROVE: NEGATA — autoapprovazione dell'implementatore ($by) non consentita" >&2
    return 2
  fi
  if ! do_transition "$n" "$st" ai:ready "$by" approve; then
    echo "APPROVE: NEGATA — $REASON"; return 3
  fi
  comment "$n" "$(printf 'ghw/approve — approvatore: %s | ts: %s | %s -> ai:ready\nNote: %s' "$by" "$(now)" "$st" "${notes:-nessuna}")"
  if ! verify_state "$n" ai:ready; then echo "APPROVE: NEGATA — $REASON"; return 4; fi
  echo "APPROVE: OK — #$n ai:ready (approvatore: $by)"
}

cmd_subtasks() {
  local n="${1:?uso: ghw.sh subtasks <n>}" subs s ij st state
  subs=$(subtask_list "$n") || { echo "subtasks: $subs"; return 2; }
  if [ -z "${subs// /}" ]; then echo "subtasks: #$n non referenzia subtask (checklist o sub-issue native)"; return 0; fi
  echo "Subtask di #$n:"
  for s in $subs; do
    ij=$(issue_json "$s") || { echo "  #$s: GitHub non raggiungibile"; continue; }
    state=$(jq -r '.state' <<<"$ij")
    st=$(status_of "$(jq '.labels' <<<"$ij")")
    printf '  #%-4s [%s/%s] %s\n' "$s" "$state" "$st" "$(jq -r '.title' <<<"$ij")"
  done
}

cmd_labels_init() {
  local created=0 fixed=0 ok=0 pair name color desc d cur existing
  existing=$("$GHW" label list --json name,color 2>/dev/null) || { echo "labels-init: GitHub non raggiungibile (label list)"; return 2; }
  for pair in "${LABEL_COLOR[@]}"; do
    name="${pair%%=*}"; color="${pair#*=}"
    desc=""
    for d in "${LABEL_DESC[@]}"; do
      if [ "${d%%=*}" = "$name" ]; then desc="${d#*=}"; fi
    done
    cur=$(jq -r --arg n "$name" '.[] | select(.name==$n) | .color' <<<"$existing" | head -1)
    if [ -z "$cur" ]; then
      if "$GHW" label create "$name" --color "$color" --description "$desc" >/dev/null 2>&1; then created=$((created+1)); fi
    elif [ "${cur^^}" != "$color" ]; then
      if "$GHW" label edit "$name" --color "$color" >/dev/null 2>&1; then fixed=$((fixed+1)); fi
    else
      ok=$((ok+1))
    fi
    existing=$("$GHW" label list --json name,color 2>/dev/null) || true
  done
  echo "labels-init: create=$created colore-allineato=$fixed già-ok=$ok (le issue non vengono toccate)"
}

cmd_issue() {
  local n="${1:?uso: ghw.sh issue <n>}" ij st state deps_out
  ij=$(issue_json "$n") || { echo "issue: GitHub non raggiungibile (issue view #$n)"; return 2; }
  state=$(jq -r '.state' <<<"$ij")
  st=$(status_of "$(jq '.labels' <<<"$ij")")
  printf '#%s — %s\nstate: %s\nstato ai:*: %s\nlabels: %s\nurl: %s\n' \
    "$n" "$(jq -r '.title' <<<"$ij")" "$state" "$st" "$(jq -r '.labels | join(", ")' <<<"$ij")" "$(jq -r '.url' <<<"$ij")"
  if deps_out=$(deps_report "$n" "$(jq -r '.body' <<<"$ij")"); then
    echo "dipendenze:"; echo "$deps_out"
  else
    echo "dipendenze: $(tail -1 <<<"$deps_out")"
  fi
}

cmd_status() {
  local list
  list=$("$GHW" issue list --state all --limit 300 --json number,title,state,labels 2>/dev/null) || { echo "status: GitHub non raggiungibile"; return 2; }
  jq -r '.[] | "#\(.number) [\(.state)] \(( [.labels[].name | select(startswith("ai:"))] ) as $ai | (if ($ai|length)==0 then "nessuna-label-ai" else ($ai|join(",")) end)) \(.title)"' <<<"$list"
}

cmd_deps() {
  local n="${1:?uso: ghw.sh deps <n>}" ij out
  ij=$(issue_json "$n") || { echo "deps: GitHub non raggiungibile (issue view #$n)"; return 2; }
  if out=$(deps_report "$n" "$(jq -r '.body' <<<"$ij")"); then
    echo "$out"; echo "deps: tutte soddisfatte"
  else
    echo "$out"; echo "deps: $(tail -1 <<<"$out")"; return 2
  fi
}

cmd_reconcile() {
  [ -f "$JOURNAL" ] || { echo "reconcile: nessun registro locale"; return 0; }
  local ts n from to agent op status detail ij cur fixed=0 skipped=0 conflicts=0
  while IFS=$'\t' read -r ts n from to agent op status detail; do
    if [ "$status" != "pending" ]; then continue; fi
    if ! ij=$(issue_json "$n" 2>/dev/null); then skipped=$((skipped+1)); continue; fi
    cur=$(status_of "$(jq '.labels' <<<"$ij")")
    if [ "$cur" = "$to" ]; then
      jline "$n" "$from" "$to" "$agent" "$op" ok "reconciled-already"
      fixed=$((fixed+1))
    elif [ "$cur" = "$from" ]; then
      if "$GHW" issue edit "$n" --remove-label "$from" --add-label "$to" >/dev/null 2>&1; then
        ij=$(issue_json "$n" 2>/dev/null) && cur=$(status_of "$(jq '.labels' <<<"$ij")")
        if [ "$cur" = "$to" ]; then jline "$n" "$from" "$to" "$agent" "$op" ok "reconciled"; fixed=$((fixed+1))
        else jline "$n" "$from" "$to" "$agent" "$op" failed "reconcile-mismatch:$cur"; conflicts=$((conflicts+1)); fi
      else
        skipped=$((skipped+1))
      fi
    else
      jline "$n" "$from" "$to" "$agent" "$op" failed "reconcile-conflict:$cur"
      conflicts=$((conflicts+1))
    fi
  done < "$JOURNAL"
  echo "reconcile: applicate=$fixed saltate(github-irraggiungibile)=$skipped conflitti=$conflicts"
}

cmd_journal() {
  if [ ! -f "$JOURNAL" ]; then echo "(registro vuoto)"; return 0; fi
  tail -n "${1:-20}" "$JOURNAL"
}

usage() {
  cat <<'EOF'
ghw.sh — GitHub Agentic Workflow

  ghw.sh help                     questo aiuto
  ghw.sh repo                     slug del repository corrente (owner/repo)
  ghw.sh labels-init              crea/allinea le 7 label ai:* (idempotente; non tocca le issue)
  ghw.sh issue <n>                stato completo di una issue (stato, label, dipendenze)
  ghw.sh status                   panorama di tutte le issue
  ghw.sh deps <n>                 dipendenze dichiarate + soddisfatte
  ghw.sh gate <n>                 gate fail-closed prima dell'esecuzione
  ghw.sh subtasks <n>             subtask di una Epic (checklist + sub-issue native)
  ghw.sh epic-check <n>           tutti i subtask ≥ ai:completed/ai:verified?
  ghw.sh start <n> [--agent ID] [--branch X] [--worktree X] [--epic N]
                                  gate + lock + ai:ready->ai:in-progress + commento + verifica
  ghw.sh complete <n> --tests ok|fail --summary T --commit SHA [--agent ID] [--branch X] [--report P] [--limitations T]
                                  ai:in-progress->ai:completed (issue NON chiusa)
  ghw.sh verify <n> --pass|--fail --agent ID [--notes T] [--report P]
                                  verificatore indipendente: -> ai:verified | ai:rework
  ghw.sh block <n> --reason T [--agent ID] [--partial T] [--resume T]
                                  ai:in-progress->ai:blocked
  ghw.sh approve <n> --by ID [--notes T]
                                  approvazione esplicita -> ai:ready (da planned/rework/blocked)
  ghw.sh lock-acquire <n> --agent ID | ghw.sh lock-release <n>
                                  lock manuale (orchestratore)
  ghw.sh reconcile                rigioca le transizioni pending del registro locale
  ghw.sh journal [N]              ultime N righe del registro locale
EOF
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  help|-h|--help) usage ;;
  repo) repo_slug || { echo "repo: $REASON" >&2; exit 2; } ;;
  labels-init) cmd_labels_init ;;
  issue) cmd_issue "$@" ;;
  status) cmd_status ;;
  deps) cmd_deps "$@" ;;
  gate) cmd_gate "$@" ;;
  subtasks) cmd_subtasks "$@" ;;
  epic-check) cmd_epic_check "$@" ;;
  start) cmd_start "$@" ;;
  complete) cmd_complete "$@" ;;
  verify) cmd_verify "$@" ;;
  block) cmd_block "$@" ;;
  approve) cmd_approve "$@" ;;
  lock-acquire)
    n="${1:?uso: ghw.sh lock-acquire <n> --agent ID}"; shift || true
    a="manual"
    if [ "${1:-}" = "--agent" ]; then a="$2"; fi
    if lock_acquire "$n" "$a"; then echo "lock: presa su #$n (holder: $a)"; else echo "lock: già held da $(lock_holder "$n")"; exit 1; fi ;;
  lock-release) lock_release "${1:?uso: ghw.sh lock-release <n>}"; echo "lock: rilasciata su #$1" ;;
  reconcile) cmd_reconcile ;;
  journal) cmd_journal "$@" ;;
  *) echo "comando sconosciuto: $cmd" >&2; usage >&2; exit 2 ;;
esac