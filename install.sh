#!/usr/bin/env bash
# install.sh — one-command installer/updater for EfestoAI AGX Thor Qwen4 (issue #15).
#
#   curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-agx-thor-qwen4/main/install.sh \
#     | bash
#
# Installs the published Docker image (no clone, no build, no global
# Python/PyTorch/HF CLI) into a standalone directory:
#
#   <dir>/docker-compose.yml    deploy-only compose (single service, no profiles)
#   <dir>/.env                  deployment + engine config (0600, holds the token)
#   <dir>/models/               checkpoint + selected DFlash2 drafter (+ LoRA on
#                               pre-v0.14 releases; + the rank-2 subspace asset
#                               on v0.14 candidate releases — GitHub release
#                               asset, sha256-verified, atomic download)
#   <dir>/install-manifest.json pinned release manifest (copy)
#   <dir>/.installer-state      machine-readable install record (no secrets)
#
# Modes: fresh install (default, idempotent on re-run), --update
# (transactional release update with backup + automatic rollback), --configure
# (reconfigure an existing install), --check / --dry-run (non-mutating).
# See --help for the full option list.
#
# Test/offline hooks (environment):
#   INSTALL_TTY            tty device for prompts (default /dev/tty)
#   EFESTOAI_SOURCE_DIR    local dir with install-manifest.json +
#                          deploy/docker-compose.yml (skip the raw fetch)
#   EFESTOAI_RAW_BASE      raw base URL (default: main of the repo)
#   EFESTOAI_HF_BASE       HF base URL (default https://huggingface.co)
#   EFESTOAI_HEALTH_WAIT   health-wait deadline in seconds (override)
#
# The API token is stored in secrets/api-key (0600), never in stdout, logs or argv.
# Newly generated tokens are shown once on the interactive terminal after success.
# Smoke tests use a private curl-config file.
set -euo pipefail

SCRIPT_VERSION="1.1.0"

# --- distribution source -----------------------------------------------------
REPO="xcesco/efestoai-agx-thor-qwen4"
SOURCE_REF="${EFESTOAI_SOURCE_REF:-main}"
RAW_BASE="${EFESTOAI_RAW_BASE:-https://raw.githubusercontent.com/$REPO/$SOURCE_REF}"
HF_BASE="${EFESTOAI_HF_BASE:-https://huggingface.co}"
# Pinned checksum of install-manifest.json at $SOURCE_REF. Release checklist
# (reports/one-command-installer/REPORT.md): regenerate the manifest, then
# update this constant in install.sh in the SAME commit.
MANIFEST_SHA256="2a058390563437a4c0decf7c49ed6cdd3295f805e1b19a097ae749affaa5ee45"

# --- defaults ------------------------------------------------------------------
DEF_DIR="./efestoai-agx-thor-qwen4"
LEGACY_DIR="./efestoai-thor-qwen4"
DEF_CONTAINER="efestoai-qwen4"
DEF_ALIAS="qwen4"
DEF_PORT="8000"
DEF_BIND="0.0.0.0"
DEF_SLOTS="4"
DEF_PROJECT="efestoai-qwen4"
DEF_VARIANT="agentic-fp8"

# Model roles resolved through the manifest (release -> checkpoint names).
ROLE_BASE_MODEL=""
ROLE_LORA_MODEL=""

# --- globals -------------------------------------------------------------------
MODE="install"            # install | update | configure | check
TARGET_VERSION=""
DRAFTER_OPT=""
NONINTERACTIVE=0
ASSUME_YES=0
DO_CHECK=0
DRY_RUN=0
NO_START=0
ROTATE_TOKEN=0
API_KEY_FILE=""
API_KEY_STDIN=0
SOURCE_DIR="${EFESTOAI_SOURCE_DIR:-}"
DIR_OPT=""
CONTAINER_OPT=""
ALIAS_OPT=""
PORT_OPT=""
BIND_OPT=""
SLOTS_OPT=""
MODELS_DIR_OPT=""
PROJECT_OPT=""

# Resolved configuration (defaults -> state -> flags; flags win).
CFG_DIR=""
CFG_CONTAINER=""
CFG_ALIAS=""
CFG_PORT=""
CFG_BIND=""
CFG_SLOTS=""
CFG_PROJECT=""
CFG_MODELS_DIR=""
CFG_VARIANT=""
CFG_TOKEN=""
CFG_RELEASE=""
CFG_IMAGE=""
CFG_IMAGE_DIGEST=""
CFG_IMAGE_REPO=""
CFG_TOKEN_SOURCE=""       # preserved | file | stdin | tty | generated
CFG_DRAFTER_CKPT=""
CFG_DF2_NVFP4=""
CFG_DF2_LMHEAD_NVFP4=""

MANIFEST_FILE=""
COMPOSE_SRC=""
WORK_DIR=""
LOCK_DIR=""
WARN_COUNT=0

usage() {
    cat <<'EOF'
install.sh — one-command installer/updater for EfestoAI AGX Thor Qwen4
(installs the published Docker image; no clone, no build, no global Python).

Usage:
  curl -fsSL https://raw.githubusercontent.com/xcesco/efestoai-agx-thor-qwen4/main/install.sh | bash [OPTIONS]
  bash install.sh [OPTIONS]

Modes:
  (default)        Fresh install; on re-run, idempotent resync: the token,
                   customisations and unchanged weights are preserved, and
                   you are asked before the existing config is altered.
  --update         Transactional update to the stable release (or --version):
                   back up config, fetch/verify artifacts BEFORE stopping the
                   service, recreate, health + smoke, automatic rollback on
                   failure. Same version => no-op (no restart).
  --configure      Reconfigure an existing install (the menu preselects the
                   current drafter/slots; --drafter/--slots/... apply the same
                   changes unattended). Downloads and verifies before stopping
                   the service; rollback on failure.
  --check          Preflight + status report only (non-mutating).
  --dry-run        Print the plan of a mutating run (non-mutating).

Release selection:
  --version V      Install/update to a specific manifest release (e.g.
                   1.0.0, 1.0.1 or the 1.1.0-rc1 candidate). Fails clearly
                   on unknown/incomplete releases. Default: the manifest's
                   stable release. The 1.1.0-rc1 candidate (Pico v0.14.0)
                   reuses the 1.0.1 checkpoint pins (models_from) and
                   downloads the rank-2 abliteration subspace asset
                   (qwen4-abliteration_edit.safetensors, 421 KiB, sha256-
                   verified) from the upstream GitHub release — the LoRA is
                   no longer required (kept on disk for rollback).

Options (non-secret parameters; the token is NOT an option — see below):
  --dir DIR             Installation directory (default ./efestoai-agx-thor-qwen4; existing ./efestoai-thor-qwen4 reused)
  --container-name N    Container name (default efestoai-qwen4)
  --project-name P      Compose project name (default efestoai-qwen4)
  --alias A             Model alias served by the API (default qwen4)
  --port P              Host HTTP port (default 8000)
  --bind B              Host bind address (default 0.0.0.0; LAN needs a token).
                         Use 127.0.0.1 for localhost-only access.
  --slots N             Concurrent sessions (default 4, range 1-64)
  --models-dir D        Models directory (default <dir>/models; relative paths
                        resolve against the installation directory)
  --drafter V           DFlash2 drafter variant: agentic-fp8 (default),
                        standard-fp8, agentic-nvfp4, standard-nvfp4.
                        Unsupported variants fail explicitly (no fallback).
  --no-start            Install/prepare without (re)starting the service.
                        On --update: the new config is prepared on disk and
                        the running service is NOT stopped (apply it later
                        with `docker compose up -d` from the install dir).
  --non-interactive     No prompts: defaults + explicit options only.
  -y, --yes             Non-interactive + accept all defaults/confirmations.
  --check / --dry-run   Non-mutating modes (see above).
  --api-key-file F      Read the API token from file F (first line).
  --api-key-stdin       Read the API token from stdin (single line). Note:
                        with `curl | bash` stdin carries the script itself —
                        prefer --api-key-file or the tty prompt.
  --rotate-token        Generate a fresh 256-bit token (else the existing
                        generated/preserved token is kept).
  --source-dir DIR      Use a local DIR containing install-manifest.json and
                        deploy/docker-compose.yml instead of fetching from
                        the distribution source (testing / offline).
  -h, --help            This help.

Token: generated automatically (openssl rand -hex 32) when absent; read from
a tty (not echoed), --api-key-file or --api-key-stdin otherwise. Never
logged or passed in argv; stored in secrets/api-key (0600). Newly generated
keys are shown once on the interactive terminal after success. A non-loopback bind
without a token is refused.

Exit codes: 0 ok / no-op; 1 failure (message + remediation on stderr);
2 usage error.
EOF
}

# --- logging --------------------------------------------------------------------
log()  { printf '%s\n' "$*"; }
step() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; WARN_COUNT=$((WARN_COUNT + 1)); }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# --- argument parsing -------------------------------------------------------------
need_value() { # <remaining-args> <option-name> — exit 2 on a missing value
    [ "$1" -ge 2 ] || { printf 'ERROR: %s needs a value (see --help)\n' "$2" >&2; exit 2; }
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help) usage; exit 0 ;;
            --update) MODE="update" ;;
            --configure) MODE="configure" ;;
            --check) MODE="check"; DO_CHECK=1 ;;
            --dry-run) DRY_RUN=1 ;;
            --no-start) NO_START=1 ;;
            --non-interactive) NONINTERACTIVE=1 ;;
            -y|--yes) NONINTERACTIVE=1; ASSUME_YES=1 ;;
            --rotate-token) ROTATE_TOKEN=1 ;;
            --api-key-stdin) API_KEY_STDIN=1 ;;
            --version)
                need_value $# "--version"; TARGET_VERSION="$2"; shift ;;
            --drafter)
                need_value $# "--drafter"; DRAFTER_OPT="$2"; shift ;;
            --dir)
                need_value $# "--dir"; DIR_OPT="$2"; shift ;;
            --container-name)
                need_value $# "--container-name"; CONTAINER_OPT="$2"; shift ;;
            --project-name)
                need_value $# "--project-name"; PROJECT_OPT="$2"; shift ;;
            --alias)
                need_value $# "--alias"; ALIAS_OPT="$2"; shift ;;
            --port)
                need_value $# "--port"; PORT_OPT="$2"; shift ;;
            --bind)
                need_value $# "--bind"; BIND_OPT="$2"; shift ;;
            --slots)
                need_value $# "--slots"; SLOTS_OPT="$2"; shift ;;
            --models-dir)
                need_value $# "--models-dir"; MODELS_DIR_OPT="$2"; shift ;;
            --api-key-file)
                need_value $# "--api-key-file"; API_KEY_FILE="$2"; shift ;;
            --source-dir)
                need_value $# "--source-dir"; SOURCE_DIR="$2"; shift ;;
            *) die "unknown option: $1 (see --help)" ;;
        esac
        shift
    done
}

# --- manifest access (jq preferred, python3 fallback; nothing else required) -----
need_json_tool() {
    command -v jq >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1 ||
        die "install-manifest.json needs jq or python3 to be parsed (neither found); install one of them"
}

# m_get <jq-expr> <key>... — scalar lookup; the python fallback walks the keys.
m_get() {
    local expr="$1"; shift
    if command -v jq >/dev/null 2>&1; then
        jq -r "$expr" "$MANIFEST_FILE"
    else
        python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
for k in sys.argv[2:]:
    if isinstance(d, list):
        d = d[int(k)]
    elif k in d:
        d = d[k]
    else:
        print("null"); sys.exit(0)
if isinstance(d, (dict, list)):
    print(json.dumps(d))
else:
    print(d)
' "$MANIFEST_FILE" "$@"
    fi
}

# m_list <jq-expr> <key>... — ordered key list (insertion order in both backends:
# jq uses keys_unsorted, python dicts preserve insertion order).
m_list() {
    local expr="$1"; shift
    if command -v jq >/dev/null 2>&1; then
        jq -r "$expr" "$MANIFEST_FILE"
    else
        python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
for k in sys.argv[2:]:
    d = d[int(k)] if isinstance(d, list) else d[k]
if isinstance(d, dict):
    for k in d:
        print(k)
elif isinstance(d, list):
    for x in d:
        print(x)
' "$MANIFEST_FILE" "$@"
    fi
}

# m_files <release> <model> — TSV lines: relpath \t size \t sha256.
# Resolves through models_from (T02: a release may reuse another release's
# pinned weights instead of duplicating the file list).
m_files() {
    local rel="$1" name="$2" eff
    eff="$(release_from "$rel")"
    if command -v jq >/dev/null 2>&1; then
        jq -r --arg r "$eff" --arg n "$name" \
            '.releases[$r].models[$n].files | to_entries[] | [.key, .value.size, .value.sha256] | @tsv' \
            "$MANIFEST_FILE"
    else
        python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
files = d["releases"][sys.argv[2]]["models"][sys.argv[3]]["files"]
for k in sorted(files):
    print("%s\t%s\t%s" % (k, files[k]["size"], files[k]["sha256"]))
' "$MANIFEST_FILE" "$eff" "$name"
    fi
}

# --- source resolution (manifest + deploy compose) --------------------------------
resolve_source() {
    need_json_tool
    WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/efestoai-install.XXXXXX")"
    if [ -n "$SOURCE_DIR" ]; then
        [ -f "$SOURCE_DIR/install-manifest.json" ] ||
            die "--source-dir: install-manifest.json not found in $SOURCE_DIR"
        [ -f "$SOURCE_DIR/deploy/docker-compose.yml" ] ||
            die "--source-dir: deploy/docker-compose.yml not found in $SOURCE_DIR"
        MANIFEST_FILE="$SOURCE_DIR/install-manifest.json"
        COMPOSE_SRC="$SOURCE_DIR/deploy/docker-compose.yml"
        log "source: local directory $SOURCE_DIR"
    else
        command -v curl >/dev/null 2>&1 || die "curl is required to fetch the manifest (found none)"
        MANIFEST_FILE="$WORK_DIR/install-manifest.json"
        COMPOSE_SRC="$WORK_DIR/docker-compose.yml"
        step "Fetching release manifest from $RAW_BASE/install-manifest.json"
        curl -fsSL --retry 3 -o "$MANIFEST_FILE" "$RAW_BASE/install-manifest.json" ||
            die "cannot fetch $RAW_BASE/install-manifest.json (network? GitHub reachable?)"
        local sum
        sum="$(sha256sum "$MANIFEST_FILE" | awk '{print $1}')"
        [ "$sum" = "$MANIFEST_SHA256" ] ||
            die "manifest checksum mismatch (got $sum, pinned $MANIFEST_SHA256): the manifest at $SOURCE_REF changed without install.sh being updated — see the release checklist in reports/one-command-installer/REPORT.md"
        step "Fetching deploy-only compose from $RAW_BASE/deploy/docker-compose.yml"
        curl -fsSL --retry 3 -o "$COMPOSE_SRC" "$RAW_BASE/deploy/docker-compose.yml" ||
            die "cannot fetch $RAW_BASE/deploy/docker-compose.yml"
    fi
    validate_manifest
    local csum
    csum="$(sha256sum "$COMPOSE_SRC" | awk '{print $1}')"
    [ "$csum" = "$(m_get '.compose_sha256' compose_sha256)" ] ||
        die "deploy/docker-compose.yml checksum mismatch (got $csum, manifest expects $(m_get '.compose_sha256' compose_sha256))"
}

validate_manifest() {
    local stable v f role have known n
    stable="$(m_get '.stable' stable)"
    [ -n "$stable" ] && [ "$stable" != "null" ] || die "manifest incomplete: missing .stable"
    for f in compose_file compose_sha256 prerequisites; do
        v="$(m_get ".$f" "$f")"
        [ -n "$v" ] && [ "$v" != "null" ] || die "manifest incomplete: missing .$f"
    done
    if [ -n "$TARGET_VERSION" ]; then
        CFG_RELEASE="$TARGET_VERSION"
    else
        CFG_RELEASE="$stable"
    fi
    if command -v jq >/dev/null 2>&1; then
        have="$(jq -r ".releases | has(\"$CFG_RELEASE\")" "$MANIFEST_FILE")"
    else
        have="$(python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
print("true" if sys.argv[2] in d["releases"] else "false")
' "$MANIFEST_FILE" "$CFG_RELEASE")"
    fi
    [ "$have" = "true" ] || {
        known="$(m_list '.releases | keys_unsorted[]' releases | tr '\n' ' ' || true)"
        die "release '$CFG_RELEASE' not in the manifest (known: ${known:-none}) — unknown or incomplete release; pick one with --version"
    }
    for f in image_repo image_digest image_tag; do
        v="$(m_get ".releases[\"$CFG_RELEASE\"].$f" releases "$CFG_RELEASE" "$f")"
        [ -n "$v" ] && [ "$v" != "null" ] ||
            die "release $CFG_RELEASE incomplete: missing .releases.$CFG_RELEASE.$f"
    done
    v="$(m_get ".releases[\"$CFG_RELEASE\"].disk.min_free_gib" releases "$CFG_RELEASE" disk min_free_gib)"
    [ -n "$v" ] && [ "$v" != "null" ] || die "release $CFG_RELEASE incomplete: missing disk budget"
    # Required roles (T02): base always; lora only for pre-v0.14 releases
    # (the v0.14 engine removed --lora — a release declaring a subspace
    # release asset does not require the LoRA); the subspace asset itself is
    # validated field-by-field when declared.
    v="$(m_get ".releases[\"$CFG_RELEASE\"].required_models.base" releases "$CFG_RELEASE" required_models base)"
    [ -n "$v" ] && [ "$v" != "null" ] ||
        die "release $CFG_RELEASE incomplete: missing required_models.base"
    if ! has_subspace_asset; then
        v="$(m_get ".releases[\"$CFG_RELEASE\"].required_models.lora" releases "$CFG_RELEASE" required_models lora)"
        [ -n "$v" ] && [ "$v" != "null" ] ||
            die "release $CFG_RELEASE incomplete: missing required_models.lora (no subspace asset either)"
    fi
    if has_subspace_asset; then
        for f in url dest size sha256; do
            v="$(release_subspace_field "$f")"
            [ -n "$v" ] && [ "$v" != "null" ] ||
                die "release $CFG_RELEASE incomplete: release_assets.subspace.$f missing"
        done
    fi
    n="$(m_list '.drafter_variants | keys_unsorted[]' drafter_variants | wc -l)"
    [ "${n:-0}" -ge 1 ] 2>/dev/null || die "manifest incomplete: no drafter variants"
}

# --- variant / model helpers -------------------------------------------------------
variant_supported() {
    m_list '.drafter_variants | keys_unsorted[]' drafter_variants | grep -qx "$1"
}

variant_field() { # <variant> <field>
    m_get ".drafter_variants[\"$1\"].$2" drafter_variants "$1" "$2"
}

variant_checkpoint() { variant_field "$1" checkpoint; }

# release_from <release> — the release whose .models section applies. T02
# (issue #24): a release may declare "models_from": <other release> when the
# checkpoint pins are UNCHANGED (the 1.1.0-rc1 candidate reuses the 1.0.1
# weights — no re-download, no duplicated sha256 lists). One level only.
release_from() {
    local src
    src="$(m_get ".releases[\"$1\"].models_from" releases "$1" models_from)"
    if [ -n "$src" ] && [ "$src" != "null" ]; then printf '%s' "$src"; else printf '%s' "$1"; fi
}

release_model() { # <release> <model-name> <field>
    m_get ".releases[\"$1\"].models[\"$2\"].$3" releases "$1" models "$2" "$3"
}

# release_model_from <release> <model-name> <field> — as release_model but
# resolving through models_from (T02: candidate release reuses old pins).
release_model_from() {
    local src
    src="$(release_from "$1")"
    [ "$src" = "$1" ] && { release_model "$1" "$2" "$3"; return 0; }
    release_model "$src" "$2" "$3"
}

release_required() { # <base|lora|subspace-role...>
    m_get ".releases[\"$CFG_RELEASE\"].required_models.$1" releases "$CFG_RELEASE" required_models "$1"
}

# release_subspace_field <field> — the current release's subspace release
# asset field (release_assets.subspace.<field>); empty/null when the release
# declares no subspace (pre-v0.14 releases: the LoRA era). T02 (issue #24):
# the asset comes from the UPSTREAM GITHUB RELEASE, not from HF — the
# installer must not assume every model arrives from huggingface.co.
release_subspace_field() {
    m_get ".releases[\"$CFG_RELEASE\"].release_assets.subspace.$1" \
        releases "$CFG_RELEASE" release_assets subspace "$1"
}

has_subspace_asset() {
    local v
    v="$(release_subspace_field sha256)"
    [ -n "$v" ] && [ "$v" != "null" ]
}

drafter_checkpoint_for() { # <variant> -> checkpoint name for the current release
    m_get ".releases[\"$CFG_RELEASE\"].required_models.drafter_by_variant[\"$1\"]" \
        releases "$CFG_RELEASE" required_models drafter_by_variant "$1"
}

# --- validation ---------------------------------------------------------------------
validate_port() {
    case "$1" in
        ''|*[!0-9]*) die "port must be an integer 1-65535 (got '$1')" ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ] || die "port must be 1-65535 (got '$1')"
}

validate_name() {
    case "$1" in
        [a-z0-9]*) ;;
        *) die "name '$1' must start with [a-z0-9]" ;;
    esac
    case "$1" in
        *[!a-z0-9_.-]*) die "name '$1' contains invalid characters (allowed: a-z 0-9 _ . -)" ;;
    esac
}

validate_slots() {
    case "$1" in
        ''|*[!0-9]*) die "slots must be an integer (got '$1')" ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 64 ] || die "slots must be 1-64 (got '$1')"
}

validate_bind() {
    case "$1" in
        ''|*[!0-9a-zA-Z.:]*) die "bind '$1' contains invalid characters" ;;
    esac
}

norm_dir() { # <path> <base> -> absolute path (lexical resolution, no existence needed)
    local p="$1" base="$2" out="" seg
    case "$p" in
        '') die "path must not be empty" ;;
        /*) ;;
        "~"*) p="$HOME/${p#\~/}" ;;
        *) p="$base/$p" ;;
    esac
    local IFS='/'
    for seg in $p; do
        case "$seg" in
            ''|.) ;;
            ..) out="$(dirname "$out")" ;;
            *) out="$out/$seg" ;;
        esac
    done
    [ -n "$out" ] || out="/"
    printf '%s' "$out"
}

# --- tty / prompts --------------------------------------------------------------------
TTY_DEV="${INSTALL_TTY:-/dev/tty}"
TTY_OK=0
TTY_RD=""
TTY_WR=""
open_tty() {
    # Separate read and append-write descriptors: with a single read-write fd
    # the prompts would overwrite the (file-backed) tty input mid-menu.
    [ "$TTY_OK" = 1 ] && return 0
    # Scope stderr suppression to opening the descriptors, never the installer.
    if { exec {TTY_RD}<"$TTY_DEV" && exec {TTY_WR}>>"$TTY_DEV"; } 2>/dev/null; then
        TTY_OK=1
        return 0
    fi
    return 1
}

require_tty() {
    open_tty || die "no tty available for prompts (stdin is a pipe and $TTY_DEV is not a terminal): re-run with --non-interactive (defaults + options) or from a terminal"
}

# ask <nameref> <prompt> <default> — Enter keeps the default.
ask() {
    local -n __out="$1"
    local __prompt="$2" __def="$3" __reply=""
    if [ "$NONINTERACTIVE" = 1 ] || [ "$ASSUME_YES" = 1 ]; then
        __out="$__def"
        return 0
    fi
    require_tty
    printf '%s [%s]: ' "$__prompt" "$__def" >&"$TTY_WR"
    IFS= read -r __reply <&"$TTY_RD" || __reply=""
    printf '\n' >&"$TTY_WR" || true
    [ -n "$__reply" ] || __reply="$__def"
    __out="$__reply"
}

confirm() { # <prompt> — interactive Y/n; non-interactive assumes yes
    local __prompt="$1" __reply=""
    if [ "$NONINTERACTIVE" = 1 ] || [ "$ASSUME_YES" = 1 ]; then
        log "$__prompt (assumed yes)"
        return 0
    fi
    require_tty
    printf '%s [Y/n]: ' "$__prompt" >&"$TTY_WR"
    IFS= read -r __reply <&"$TTY_RD" || __reply=""
    case "$__reply" in
        n|N|no) return 1 ;;
        *) return 0 ;;
    esac
}

# --- drafter / slots menus ----------------------------------------------------------------
menu_drafter() { # sets CFG_VARIANT; $1 = preselection (current or default)
    local current="$1" selected="" choice="" i=0 n=0 v known=""
    local -a variants=()
    while IFS= read -r v; do
        [ -n "$v" ] && variants+=("$v")
    done < <(m_list '.drafter_variants | keys_unsorted[]' drafter_variants)
    [ "${#variants[@]}" -gt 0 ] || die "manifest lists no drafter variants"
    if [ -n "$DRAFTER_OPT" ]; then
        variant_supported "$DRAFTER_OPT" || {
            known="$(printf '%s ' "${variants[@]}")"
            die "drafter variant '$DRAFTER_OPT' is not supported by this release (known: ${known% }) — no silent fallback"
        }
        CFG_VARIANT="$DRAFTER_OPT"
        return 0
    fi
    if [ "$NONINTERACTIVE" = 1 ] || [ "$ASSUME_YES" = 1 ]; then
        CFG_VARIANT="$current"
        variant_supported "$CFG_VARIANT" || CFG_VARIANT="$DEF_VARIANT"
        return 0
    fi
    require_tty
    log ""
    printf 'DFlash2 drafter:\n' >&"$TTY_WR"
    for v in "${variants[@]}"; do
        i=$((i + 1))
        printf '  %d) %-16s [%s]\n' "$i" "$v" "$(variant_field "$v" status)" >&"$TTY_WR"
    done
    while :; do
        printf 'Choice [1-%d, Enter = %s]: ' "${#variants[@]}" "$current" >&"$TTY_WR"
        # EOF (read fails) = Enter: keep the preselection, never die.
        IFS= read -r choice <&"$TTY_RD" || { selected="$current"; break; }
        [ -n "$choice" ] || { selected="$current"; break; }
        case "$choice" in
            *[!0-9]*) ;;
            *)
                n=$((10#$choice))
                if [ "$n" -ge 1 ] && [ "$n" -le "${#variants[@]}" ]; then
                    selected="${variants[$((n - 1))]}"
                    break
                fi ;;
        esac
        for v in "${variants[@]}"; do
            if [ "$choice" = "$v" ]; then
                selected="$v"
                break
            fi
        done
        [ -n "$selected" ] && break
        printf '  invalid choice: %s\n' "$choice" >&"$TTY_WR"
    done
    CFG_VARIANT="$selected"
    variant_supported "$CFG_VARIANT" || die "drafter variant '$CFG_VARIANT' not in the manifest (no silent fallback)"
}

menu_slots() { # sets CFG_SLOTS; $1 = preselection
    local current="$1" choice=""
    CFG_SLOTS="$current"
    if [ "$NONINTERACTIVE" = 1 ]; then return 0; fi
    require_tty
    while :; do
        printf 'Concurrent sessions (1-64) [%s]: ' "$current" >&"$TTY_WR"
        IFS= read -r choice <&"$TTY_RD" || return 0
        [ -n "$choice" ] || return 0
        if [[ "$choice" =~ ^[0-9]{1,2}$ ]] && (( 10#$choice >= 1 && 10#$choice <= 64 )); then
            CFG_SLOTS=$((10#$choice))
            return 0
        fi
        printf 'Enter a number from 1 to 64.\n' >&"$TTY_WR"
    done
}
# --- state / .env (de)serialisation --------------------------------------------------------
state_file() { printf '%s/.installer-state' "$1"; }
env_file()   { printf '%s/.env' "$1"; }
state_get()  { sed -n "s/^$1=//p" "$(state_file "$CFG_DIR")" 2>/dev/null | tail -1; }

load_state() { # <dir> — populates CFG_* from .installer-state; rc 1 if absent
    local dir="$1" f k v
    f="$(state_file "$dir")"
    [ -f "$f" ] || return 1
    CFG_DIR="$dir"
    while IFS='=' read -r k v; do
        case "$k" in
            ''|'#'*) continue ;;
        esac
        case "$k" in
            RELEASE) CFG_RELEASE="$v" ;;
            CONTAINER_NAME) CFG_CONTAINER="$v" ;;
            PROJECT_NAME) CFG_PROJECT="$v" ;;
            PORT) CFG_PORT="$v" ;;
            BIND) CFG_BIND="$v" ;;
            ALIAS) CFG_ALIAS="$v" ;;
            SLOTS) CFG_SLOTS="$v" ;;
            DRAFTER) CFG_VARIANT="$v" ;;
            IMAGE) CFG_IMAGE="$v" ;;
            IMAGE_DIGEST) CFG_IMAGE_DIGEST="$v" ;;
            IMAGE_REPO) CFG_IMAGE_REPO="$v" ;;
            # Resync must reuse the recorded models directory (e.g. a shared
            # checkout outside the install dir), not fall back to ./models and
            # re-download the checkpoints. Older state without the key keeps
            # the apply_options_to_config default.
            MODELS_DIR)
                if [ -n "$v" ]; then CFG_MODELS_DIR="$(norm_dir "$v" "$dir")"; fi
                ;;
        esac
    done < "$f"
    # Older or incomplete state must not widen an existing listener.
    if [ -z "$(state_get BIND)" ]; then
        CFG_BIND="$(env_get EFESTOAI_BIND)"
        [ -n "$CFG_BIND" ] || CFG_BIND="$(env_get PICO_BIND)"
        CFG_BIND="${CFG_BIND:-127.0.0.1}"
    fi
    return 0
}

save_state() {
    local f tmp
    f="$(state_file "$CFG_DIR")"
    tmp="$f.tmp.$$"
    (
        umask 077
        cat > "$tmp" <<EOF
# .installer-state — machine-readable install record (issue #15). No secrets.
INSTALLER_VERSION=$SCRIPT_VERSION
RELEASE=$CFG_RELEASE
IMAGE=$CFG_IMAGE
IMAGE_DIGEST=$CFG_IMAGE_DIGEST
IMAGE_REPO=$CFG_IMAGE_REPO
DRAFTER=$CFG_VARIANT
SLOTS=$CFG_SLOTS
CONTAINER_NAME=$CFG_CONTAINER
PROJECT_NAME=$CFG_PROJECT
PORT=$CFG_PORT
BIND=$CFG_BIND
ALIAS=$CFG_ALIAS
TOKEN_PRESENT=$( [ -n "$CFG_TOKEN" ] && echo yes || echo no )
MODELS_DIR=$CFG_MODELS_DIR
INSTALL_DIR=$CFG_DIR
UPDATED_AT=$(date -u +%FT%TZ)
EOF
        chmod 600 "$tmp"
        mv "$tmp" "$f"
    )
}

# env_get <key> — last value from the install .env; empty when absent.
env_get() {
    local f
    f="$(env_file "$CFG_DIR")"
    [ -f "$f" ] || return 0
    sed -n "s/^$1=//p" "$f" | tail -1
}

# env_preserved_lines — old .env lines whose keys the installer does not manage.
env_preserved_lines() {
    local f line k
    f="$(env_file "$CFG_DIR")"
    [ -f "$f" ] || return 0
    while IFS= read -r line; do
        case "$line" in
            ''|'#'*) continue ;;
        esac
        k="${line%%=*}"
        case "$k" in
            EFESTOAI_*|PICO_*) continue ;;   # managed / migrated
            *) printf '%s\n' "$line" ;;       # unmanaged: preserved as-is
        esac
    done < "$f"
}

# --- token resolution -------------------------------------------------------------------------
# key_file_path — the private API key file of an installer-managed install
# (T02, issue #24): <install-dir>/secrets/api-key, 0600, atomic rename = hot
# rotation without restart (the v0.14 gateway re-stats it every ~250 ms).
key_file_path() { printf '%s/secrets/api-key' "$CFG_DIR"; }

resolve_token() {
    local existing keyfile reply=""
    keyfile="$(key_file_path)"
    if [ "$ROTATE_TOKEN" = 1 ]; then
        # Explicit rotation: a FRESH token, written atomically over the old
        # one. The old token survives only in backups/ (rollback) — a later
        # resync never resurrects it (the key file is the single source).
        CFG_TOKEN="$(gen_token)"; CFG_TOKEN_SOURCE="generated (rotated)"; return 0
    fi
    if [ -n "$API_KEY_FILE" ]; then
        [ -r "$API_KEY_FILE" ] || die "--api-key-file: cannot read $API_KEY_FILE"
        CFG_TOKEN="$(head -n1 "$API_KEY_FILE" | tr -d '\r' | sed 's/^ *//; s/ *$//')"
        [ -n "$CFG_TOKEN" ] || die "--api-key-file: $API_KEY_FILE is empty"
        CFG_TOKEN_SOURCE="file"
        return 0
    fi
    if [ "$API_KEY_STDIN" = 1 ]; then
        IFS= read -r CFG_TOKEN || CFG_TOKEN=""
        CFG_TOKEN="$(printf '%s' "$CFG_TOKEN" | tr -d '\r')"
        [ -n "$CFG_TOKEN" ] || die "--api-key-stdin: empty token"
        CFG_TOKEN_SOURCE="stdin"
        return 0
    fi
    # T02: the private key file is the source of truth for installer-managed
    # installs (0600; preserved across resync/update; rotation replaces it).
    if [ -r "$keyfile" ]; then
        CFG_TOKEN="$(head -n1 "$keyfile" | tr -d '\r' | sed 's/^ *//; s/ *$//')"
        if [ -n "$CFG_TOKEN" ]; then
            CFG_TOKEN_SOURCE="key-file"
            return 0
        fi
    fi
    # Legacy backward compatibility (1.0.x installs): the token still lives
    # in PICO_API_KEY inside the .env — preserved, then migrated to the key
    # file by write_env/write_key_file on the next write.
    existing="$(env_get PICO_API_KEY)"
    if [ -n "$existing" ]; then
        CFG_TOKEN="$existing"; CFG_TOKEN_SOURCE="preserved (legacy .env)"; return 0
    fi
    # Dry-run never prompts: generate a throwaway token so the plan is complete.
    if [ "$NONINTERACTIVE" != 1 ] && [ "$ASSUME_YES" != 1 ] && [ "$DRY_RUN" != 1 ]; then
        require_tty
        printf 'API token (Enter = generate a 256-bit one, not echoed): ' >&"$TTY_WR"
        IFS= read -rs reply <&"$TTY_RD" || reply=""
        printf '\n' >&"$TTY_WR" || true
        if [ -n "$reply" ]; then
            CFG_TOKEN="$reply"; CFG_TOKEN_SOURCE="tty"
            return 0
        fi
    fi
    CFG_TOKEN="$(gen_token)"; CFG_TOKEN_SOURCE="generated"
    return 0
}

gen_token() {
    command -v openssl >/dev/null 2>&1 ||
        die "openssl is required to generate the API token (openssl rand -hex 32); found none"
    openssl rand -hex 32
}

# --- .env writing -------------------------------------------------------------------------------
# write_key_file — T02 (issue #24): the API token lives in
# <install-dir>/secrets/api-key (0600), written atomically (tmp + rename) so
# the v0.14 gateway hot-reload (~250 ms mtime check) picks rotations up
# without a restart and no KV-cache loss. No-op when the file already holds
# the token. deploy/docker-compose.yml mounts <install-dir>/secrets at
# /run/secrets:ro and the .env points PICO_API_KEY_FILE at it.
write_key_file() {
    local dir f tmp
    dir="$CFG_DIR/secrets"
    f="$(key_file_path)"
    mkdir -p "$dir" || die "cannot create $dir"
    if [ -f "$f" ] && [ "$(head -n1 "$f" | tr -d '\r')" = "$CFG_TOKEN" ]; then
        return 0
    fi
    tmp="$f.tmp.$$"
    (
        umask 077
        printf '%s\n' "$CFG_TOKEN" > "$tmp"
        chmod 600 "$tmp"
        mv "$tmp" "$f"
    )
    log "wrote $f (0600; token source: $CFG_TOKEN_SOURCE)"
}

write_env() {
    local f tmp preserved lora_line calib_block
    local old_sub="" old_alpha="" old_cors="" old_remote="" old_body="" old_sse=""
    f="$(env_file "$CFG_DIR")"
    preserved="$(env_preserved_lines)"
    tmp="$f.tmp.$$"
    # T02 (issue #24): pre-v0.14 releases keep the PICO_LORA_DIR line; a
    # release with a subspace release asset (1.1.0-rc1) gets a retirement
    # comment instead — the v0.14 engine removed --lora and the LoRA
    # checkpoint stays on disk for rollback (never pruned).
    if [ -n "$ROLE_LORA_MODEL" ] && [ "$ROLE_LORA_MODEL" != "null" ]; then
        lora_line="PICO_LORA_DIR=/models/$ROLE_LORA_MODEL"
    else
        lora_line="# PICO_LORA_DIR retired by the v0.14 engine (--lora removed): abliteration runs"
        lora_line="$lora_line through the rank-2 subspace (PICO_QWEN4_SUBSPACE / auto-detect)"
    fi
    # T06 (issue #36, Epic #30): release >= 1.2.0 ships the campaign image
    # whose promoted 20-SM calibration is baked into the repo docker-compose.yml
    # as defaults. The deploy-only compose has NO defaults (env_file: .env is
    # the single runtime source), so the installer emits the same values here.
    # Older releases keep the v0.14.0 defaults (calibrated for the 14-SM
    # DRIVE Thor). Numbers/attribution: experiments/20sm/docs/report-t06.md;
    # rollback = edit the values below (7/7/7, the four extra knobs removed)
    # or run the 1.1.0/1.0.1 images.
    if version_lt "$CFG_RELEASE" "1.2.0"; then
        calib_block="# v0.14.0 SM calibration (upstream defaults; 14-SM DRIVE Thor target)
PICO_DF_SPLITS=7
PICO_QSA_VER_SPLITS=7
PICO_QSA_BSPLITS=7"
    else
        calib_block="# T06 (issue #36, Epic #30) promoted 20-SM calibration (Thor T5000,
# measured 2026-12-27): DFlash2 S=10 and QSA BSPLITS S=10 (VER_SPLITS kept at
# the upstream default), plus the promoted MoE/GDN knobs. Empty values would
# flip two of them (atoi(\"\")=0) -> always emitted non-empty.
PICO_DF_SPLITS=10
PICO_QSA_VER_SPLITS=7
PICO_QSA_BSPLITS=10
PICO_GDN_OPT_MASK=240150335
PICO_MOE_PCTAS_DN=400
PICO_MOE_WARPS_DN=2
PICO_MOE_M9_TC_CTAS=20"
    fi
    # T02: user-owned engine knobs are NOT managed by the installer — a value
    # the operator set in the current .env (subspace path/alpha, CORS origin,
    # remote image URLs, body/SSE limits) is preserved verbatim on rewrite
    # ("non modificare un valore senza ragione"). Empty = engine default.
    old_sub="$(env_get PICO_QWEN4_SUBSPACE)"
    [ -n "$old_sub" ] || old_sub="$(env_get PICO_SUBSPACE)"
    old_alpha="$(env_get PICO_QWEN4_SUBSPACE_ALPHA)"
    [ -n "$old_alpha" ] || old_alpha="$(env_get PICO_SUBSPACE_ALPHA)"
    old_cors="$(env_get PICO_CORS_ORIGIN)"
    old_remote="$(env_get PICO_ALLOW_REMOTE_IMAGE_URLS)"
    old_body="$(env_get PICO_MAX_BODY_MB)"
    old_sse="$(env_get PICO_MAX_SSE_CLIENTS)"
    (
        umask 077
        cat > "$tmp" <<EOF
# EfestoAI AGX Thor Qwen4 — configuration generated by install.sh
# release $CFG_RELEASE ($(date -u +%FT%TZ)); permissions 0600; DO NOT COMMIT.
# Two sections: deployment (EFESTOAI_*) and engine (PICO_*). The deploy-only
# docker-compose.yml interpolates the EFESTOAI_* keys and passes the whole
# file to the container via env_file: .env.

# --- deployment (installer-managed) ---
EFESTOAI_PROJECT_NAME=$CFG_PROJECT
EFESTOAI_CONTAINER_NAME=$CFG_CONTAINER
EFESTOAI_IMAGE=$CFG_IMAGE
EFESTOAI_BIND=$CFG_BIND
EFESTOAI_PORT=$CFG_PORT
EFESTOAI_MODELS_DIR=$CFG_MODELS_DIR
EFESTOAI_SECRETS_DIR=$CFG_DIR/secrets
EFESTOAI_RESTART_POLICY=unless-stopped
EFESTOAI_HEALTH_INTERVAL=60s
EFESTOAI_HEALTH_TIMEOUT=5s
EFESTOAI_HEALTH_RETRIES=5
# T02 (issue #24): 900s — the observed cold-load + warmup window is ~16-17 min
# under GPU contention (weights 431.97 s); failures inside start_period do not
# count toward retries, so 900s + 5x60s slack covers it.
EFESTOAI_HEALTH_START_PERIOD=900s

# --- engine (Pico) ---
# Container-internal paths: the host models directory is EFESTOAI_MODELS_DIR,
# mounted read-only at /models (see docker-compose.yml).
PICO_HOST=0.0.0.0
# Container-internal port (distinct from the published host port EFESTOAI_PORT).
PICO_PORT=8000
PICO_ALIAS=$CFG_ALIAS
# T02 (issue #24): the token moved OUT of the .env into the private key file
# (secrets/api-key, 0600, atomic rotation) — the v0.14 gateway prefers the
# key file and hot-reloads it. PICO_API_KEY is no longer emitted; legacy
# installs are migrated by resolve_token (key-file-first) on the next write.
PICO_API_KEY_FILE=/run/secrets/api-key
# v0.14 abliteration knobs (T02). Empty = engine default: the entrypoint
# auto-detects <model-dir>/abliteration_edit.safetensors; set PICO_QWEN4_SUBSPACE=off
# for standard mode. User-set values are preserved across resync/update.
PICO_QWEN4_SUBSPACE=$old_sub
PICO_QWEN4_SUBSPACE_ALPHA=$old_alpha
PICO_CORS_ORIGIN=$old_cors
PICO_ALLOW_REMOTE_IMAGE_URLS=$old_remote
PICO_MAX_BODY_MB=$old_body
PICO_MAX_SSE_CLIENTS=$old_sse
PICO_MODEL_DIR=/models/$ROLE_BASE_MODEL
PICO_DFLASH2_DIR=/models/$CFG_DRAFTER_CKPT
$lora_line
PICO_MAX_SLOTS=$CFG_SLOTS
PICO_MAX_CONTEXT=262144
PICO_DENSE_DTYPE=fp8
PICO_KV_DTYPE=fp8
# DFlash2 drafter knobs resolved from variant '$CFG_VARIANT' (source of truth:
# install-manifest.json drafter_variants).
PICO_DF2_NVFP4=$CFG_DF2_NVFP4
PICO_DF2_LM_HEAD_NVFP4=$CFG_DF2_LMHEAD_NVFP4
PICO_KV_RAM_CACHE_GB=0
PICO_PLE_CACHE_MB=512
PICO_DDTREE=auto
$calib_block
PICO_MOE_FUSE_HC4=0
PICO_GDN_L2_OUTFP8=1
PICO_GDN_DEFER_M=4
PICO_EXTRA_ARGS=
EOF
        if [ -n "$preserved" ]; then
            cat >> "$tmp" <<EOF

# --- preserved from the previous .env (not installer-managed) ---
$preserved
EOF
        fi
        chmod 600 "$tmp"
        mv "$tmp" "$f"
    )
    log "wrote $f (0600; token source: $CFG_TOKEN_SOURCE)"
}

# --- model download / verify ----------------------------------------------------------------------
sha_of() { sha256sum "$1" | awk '{print $1}'; }

# ensure_model <name> — pinned revision, per-file sha256, resume, reuse.
ensure_model() {
    local name="$1"
    local repo rev dir marker_file pinned suffix fpath fsize fsha dest actual cached sum
    local cache tmpcache
    repo="$(release_model_from "$CFG_RELEASE" "$name" repo)"
    rev="$(release_model_from "$CFG_RELEASE" "$name" revision)"
    [ -n "$repo" ] && [ "$repo" != "null" ] && [ -n "$rev" ] && [ "$rev" != "null" ] || {
        warn "manifest: no repo/revision for model $name"
        return 1
    }
    dir="$CFG_MODELS_DIR/$name"
    marker_file="$dir/.installer-revision"
    # A previous install (or download-models.sh) at the SAME revision counts as
    # pinned: reuse without re-downloading (sizes + sha256 still verified).
    pinned=0
    if [ -f "$marker_file" ] && [ "$(cat "$marker_file" 2>/dev/null)" = "$rev" ]; then
        pinned=1
    elif [ -f "$dir/.pico-revision" ] && [ "$(cat "$dir/.pico-revision" 2>/dev/null)" = "$rev" ]; then
        pinned=1
    fi
    suffix=""
    [ "$pinned" = 1 ] && suffix=" (already pinned — reuse, verify only)"

    # --- dry-run plan (no writes at all) ---
    if [ "$DRY_RUN" = 1 ]; then
        while IFS=$'\t' read -r fpath fsize fsha; do
            [ -n "$fpath" ] || continue
            dest="$dir/$fpath"
            if [ -f "$dest" ] && [ "$(stat -c %s "$dest" 2>/dev/null || echo 0)" = "$fsize" ]; then
                log "  [dry-run] $name/$fpath: present ($fsize bytes) — would verify sha256"
            else
                log "  [dry-run] $name/$fpath: would download ($fsize bytes) from $HF_BASE/$repo/resolve/$rev/$fpath"
            fi
        done < <(m_files "$CFG_RELEASE" "$name")
        log "model $name: plan ok (revision ${rev:0:12}$suffix)"
        return 0
    fi

    # --- real download/verify ---
    cache="$dir/.installer-sha256"
    tmpcache="$dir/.installer-sha256.tmp"
    mkdir -p "$dir"
    : > "$tmpcache"
    while IFS=$'\t' read -r fpath fsize fsha; do
        [ -n "$fpath" ] || continue
        dest="$dir/$fpath"
        if [ -f "$dest" ]; then
            actual="$(stat -c %s "$dest" 2>/dev/null || echo 0)"
            if [ "$actual" = "$fsize" ]; then
                # Size matches: trust the sha256 cache when present (the 44 GiB
                # checkpoint is not re-hashed on every re-run); otherwise hash.
                cached="$(sed -n "s|^${fpath}	${fsize}	||p" "$cache" 2>/dev/null | head -1 || true)"
                if [ -n "$cached" ] && [ "$cached" = "$fsha" ]; then
                    printf '%s\t%s\t%s\n' "$fpath" "$fsize" "$fsha" >> "$tmpcache"
                    continue
                fi
                sum="$(sha_of "$dest")"
                if [ "$sum" != "$fsha" ]; then
                    warn "$name/$fpath: sha256 mismatch (corrupt?) — re-downloading"
                    rm -f "$dest"
                else
                    printf '%s\t%s\t%s\n' "$fpath" "$fsize" "$fsha" >> "$tmpcache"
                    continue
                fi
            elif [ "$actual" -gt "$fsize" ] 2>/dev/null; then
                warn "$name/$fpath: unexpected size $actual > $fsize — re-downloading"
                rm -f "$dest"
            else
                log "  resuming $name/$fpath ($actual/$fsize bytes)"
            fi
        fi
        if [ ! -f "$dest" ] || [ "$(stat -c %s "$dest" 2>/dev/null || echo 0)" -lt "$fsize" ]; then
            step "  downloading $name/$fpath"
            # Nested relpaths (e.g. tokenizer-compat/chat_template.jinja in the
            # base model) need their parent directory before curl -o writes.
            mkdir -p "$(dirname "$dest")"
            curl -fL --retry 3 -C - -o "$dest" "$HF_BASE/$repo/resolve/$rev/$fpath" || {
                rm -f "$dest"
                die "download failed for $name/$fpath (partial removed; re-run to resume)"
            }
            sum="$(sha_of "$dest")"
            [ "$sum" = "$fsha" ] || { rm -f "$dest"; die "$name/$fpath: sha256 mismatch after download (got $sum, expected $fsha)"; }
        fi
        printf '%s\t%s\t%s\n' "$fpath" "$fsize" "$fsha" >> "$tmpcache"
    done < <(m_files "$CFG_RELEASE" "$name")
    mv "$tmpcache" "$cache"
    printf '%s\n' "$rev" > "$marker_file"
    log "model $name: ok (revision ${rev:0:12}, all files verified)"
}

# ensure_subspace — T02 (issue #24): the rank-2 abliteration subspace asset
# (qwen4-abliteration_edit.safetensors, 421 KiB) from the UPSTREAM GITHUB
# RELEASE (not HF). Installed INSIDE the base checkpoint directory so the
# v0.14 entrypoint auto-detects it (the models mount is :ro). Atomic
# download (tmp + sha256 verify + rename) and idempotent via a marker file
# holding the pinned sha256: a re-run re-downloads nothing, a corrupted file
# (sha mismatch) is replaced. The base weights are never touched.
ensure_subspace() {
    local url dest fsize fsha dir marker tmp sum
    url="$(release_subspace_field url)"
    dest="$(release_subspace_field dest)"
    fsize="$(release_subspace_field size)"
    fsha="$(release_subspace_field sha256)"
    dir="$CFG_MODELS_DIR"
    marker="$dir/.installer-subspace"
    if [ "$DRY_RUN" = 1 ]; then
        if [ -f "$dir/$dest" ] && [ "$(stat -c %s "$dir/$dest" 2>/dev/null || echo 0)" = "$fsize" ]; then
            log "  [dry-run] subspace asset: present ($fsize bytes) — would verify sha256"
        else
            log "  [dry-run] subspace asset: would download ($fsize bytes) from $url -> $dest"
        fi
        log "subspace asset: plan ok (release $CFG_RELEASE)"
        return 0
    fi
    mkdir -p "$(dirname "$dir/$dest")"
    # Idempotent reuse: size match + sha256 verify on EVERY run (the asset is
    # ~421 KiB — hashing is cheap and catches external corruption even when a
    # stale marker would otherwise vouch for the file). The marker records the
    # pinned sha256 for operators (--check hashes directly).
    if [ -f "$dir/$dest" ] && [ "$(stat -c %s "$dir/$dest" 2>/dev/null || echo 0)" = "$fsize" ]; then
        sum="$(sha_of "$dir/$dest")"
        if [ "$sum" = "$fsha" ]; then
            printf '%s\n' "$fsha" > "$marker"
            log "subspace asset: ok (sha256 verified — reuse)"
            return 0
        fi
        warn "subspace asset: sha256 mismatch (corrupt?) — re-downloading"
        rm -f "$dir/$dest"
    fi
    step "  downloading subspace asset $(basename "$dest") ($fsize bytes)"
    tmp="$dir/$dest.tmp.$$"
    curl -fL --retry 3 -o "$tmp" "$url" || {
        rm -f "$tmp"
        die "subspace download failed (partial removed; re-run to resume)"
    }
    sum="$(sha_of "$tmp")"
    [ "$sum" = "$fsha" ] || {
        rm -f "$tmp"
        die "subspace sha256 mismatch after download (got $sum, expected $fsha)"
    }
    mv "$tmp" "$dir/$dest"
    printf '%s\n' "$fsha" > "$marker"
    log "subspace asset: ok ($fsize bytes, sha256 verified)"
}

# maybe_ensure_subspace — runs ensure_subspace only when the current release
# declares a subspace release asset (pre-v0.14 releases keep the LoRA path).
maybe_ensure_subspace() {
    has_subspace_asset || return 0
    ensure_subspace
}

required_models() { # echoes the model names needed for the current config
    release_required base
    # T02: the LoRA is required only by pre-v0.14 releases (null on the
    # 1.1.0-rc1 candidate — the engine removed --lora; the checkpoint is kept
    # on disk by previous installs, never pruned, never re-downloaded).
    local lora
    lora="$(release_required lora)"
    [ -n "$lora" ] && [ "$lora" != "null" ] && printf '%s\n' "$lora"
    drafter_checkpoint_for "$CFG_VARIANT"
}

# --- image -----------------------------------------------------------------------------
ensure_image_meta() { # no pull: resolves repo/digest/image for the current release
    CFG_IMAGE_REPO="$(m_get ".releases[\"$CFG_RELEASE\"].image_repo" releases "$CFG_RELEASE" image_repo)"
    CFG_IMAGE_DIGEST="$(m_get ".releases[\"$CFG_RELEASE\"].image_digest" releases "$CFG_RELEASE" image_digest)"
    CFG_IMAGE="$CFG_IMAGE_REPO@$CFG_IMAGE_DIGEST"
}

ensure_image() {
    ensure_image_meta
    if [ "$DRY_RUN" = 1 ]; then
        log "  [dry-run] would ensure image $CFG_IMAGE (docker pull by digest)"
        return 0
    fi
    if docker image inspect "$CFG_IMAGE" >/dev/null 2>&1; then
        log "image $CFG_IMAGE: present locally"
        return 0
    fi
    step "pulling image $CFG_IMAGE"
    docker pull "$CFG_IMAGE" >/dev/null ||
        die "docker pull $CFG_IMAGE failed (registry reachable? arm64 host?)"
}

# --- service start / health / smoke ---------------------------------------------------------
dur_secs() {
    local v="$1" n u
    n="${v%[smh]}"; u="${v: -1}"
    case "$u" in
        s) printf '%s' "$(( ${n:-0} ))" ;;
        m) printf '%s' "$(( ${n:-0} * 60 ))" ;;
        h) printf '%s' "$(( ${n:-0} * 3600 ))" ;;
        *) printf '%s' "${v:-0}" ;;
    esac
}

compose_up() {
    step "starting service (docker compose up -d in $CFG_DIR)"
    (cd "$CFG_DIR" && docker compose up -d) || die "docker compose up -d failed (see output above)"
}

wait_healthy() {
    local wait_s="${EFESTOAI_HEALTH_WAIT:-}" iv to rt sp st deadline
    if [ -z "$wait_s" ]; then
        iv="$(dur_secs "$(env_get EFESTOAI_HEALTH_INTERVAL)")"
        to="$(dur_secs "$(env_get EFESTOAI_HEALTH_TIMEOUT)")"
        rt="$(env_get EFESTOAI_HEALTH_RETRIES)"
        sp="$(dur_secs "$(env_get EFESTOAI_HEALTH_START_PERIOD)")"
        wait_s=$(( ${sp:-480} + ${rt:-5} * ${iv:-60} + ${to:-5} + 240 ))
    fi
    step "waiting for health (up to ${wait_s}s; cold model load ~6 min is covered by start_period)"
    st=""
    deadline=$((SECONDS + wait_s))
    while [ "$SECONDS" -lt "$deadline" ]; do
        st="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$CFG_CONTAINER" 2>/dev/null || echo missing)"
        case "$st" in
            healthy) log "health: healthy"; return 0 ;;
            unhealthy|exited|dead|missing|unknown)
                die "container state '$st' during health wait — check: (cd $CFG_DIR && docker compose logs --tail=50)" ;;
        esac
        sleep 5
    done
    die "health wait timed out after ${wait_s}s (last state '${st:-?}')"
}

smoke() {
    if [ "$DRY_RUN" = 1 ]; then return 0; fi
    local host="$CFG_BIND" hdr body ok=1 url
    case "$host" in
        0.0.0.0|"::") host="127.0.0.1" ;;
    esac
    hdr="$(mktemp)"; chmod 600 "$hdr"
    if [ -n "$CFG_TOKEN" ]; then
        printf 'header = "Authorization: Bearer %s"\n' "$CFG_TOKEN" > "$hdr"
    fi
    url="http://$host:$CFG_PORT"
    if curl -fsS -K "$hdr" "$url/health" >/dev/null 2>&1; then
        log "smoke: /health ok"
    else
        ok=0; warn "smoke: /health failed"
    fi
    if curl -fsS -K "$hdr" "$url/v1/models" 2>/dev/null | grep -q "$CFG_ALIAS"; then
        log "smoke: /v1/models serves '$CFG_ALIAS'"
    else
        ok=0; warn "smoke: /v1/models did not list '$CFG_ALIAS'"
    fi
    body="$(mktemp)"
    printf '{"model":"%s","messages":[{"role":"user","content":"Reply with OK"}],"max_tokens":8}' "$CFG_ALIAS" > "$body"
    if curl -fsS -K "$hdr" -H 'Content-Type: application/json' --data-binary "@$body" \
        "$url/v1/chat/completions" 2>/dev/null | grep -q 'choices'; then
        log "smoke: OpenAI /v1/chat/completions ok"
    else
        ok=0; warn "smoke: OpenAI chat completions failed"
    fi
    if curl -fsS -K "$hdr" -H 'Content-Type: application/json' --data-binary "@$body" \
        "$url/v1/messages" 2>/dev/null | grep -q 'content'; then
        log "smoke: Anthropic /v1/messages ok"
    else
        ok=0; warn "smoke: Anthropic messages failed"
    fi
    rm -f "$hdr" "$body"
    [ "$ok" = 1 ] || warn "smoke completed with warnings (service is up; inspect logs)"
}

summary() {
    local host="$CFG_BIND" token_note="EMPTY"
    case "$host" in
        0.0.0.0|"::") host="127.0.0.1" ;;
    esac
    [ -n "$CFG_TOKEN" ] && token_note="set — not shown"
    log ""
    log "================ installation summary ================"
    log "release:        $CFG_RELEASE (image $CFG_IMAGE)"
    log "URL:            http://$host:$CFG_PORT/   (local dashboard + API)"
    log "host bind:      $CFG_BIND:$CFG_PORT"
    case "$CFG_BIND" in
        0.0.0.0|"::") log "LAN access:     http://<Thor-LAN-IP>:$CFG_PORT/ (trusted network; use API key)" ;;
    esac
    log "model alias:    $CFG_ALIAS"
    log "drafter:        $CFG_VARIANT (PICO_DFLASH2_DIR=/models/$CFG_DRAFTER_CKPT, PICO_DF2_NVFP4=$CFG_DF2_NVFP4, PICO_DF2_LM_HEAD_NVFP4=$CFG_DF2_LMHEAD_NVFP4)"
    log "slots:          $CFG_SLOTS x 262144 ctx (~$(slot_memory_gib "$CFG_SLOTS") GiB GPU-subtotal, measured)"
    log "install dir:    $CFG_DIR"
    log "config:         $CFG_DIR/.env (0600; API token $token_note)"
    # T02 (issue #24): the token lives in the private key file, not the .env.
    log "api key:        $(key_file_path) (0600; hot-rotatable — atomic rename, no restart)"
    log "retrieve key:   cat $(printf '%q' "$(key_file_path)")"
    if has_subspace_asset; then
        log "abliteration:   rank-2 subspace (auto-detect; PICO_QWEN4_SUBSPACE=off = standard mode)"
    fi
    log "models:         $CFG_MODELS_DIR ($(required_models | tr '\n' ' '))"
    log "start/stop:     cd $CFG_DIR && docker compose up -d | docker compose down"
    log "logs:           cd $CFG_DIR && docker compose logs -f"
    log "======================================================"
}

slot_memory_gib() {
    local k="$1" v
    v="$(m_get ".slots_memory_gib.values[\"$k\"]" slots_memory_gib values "$k" 2>/dev/null || true)"
    if [ -n "$v" ] && [ "$v" != "null" ]; then printf '%s' "$v"; else printf 'n/d'; fi
}

# --- preflight -------------------------------------------------------------------------------
port_in_use() {
    local p="$1"
    if command -v ss >/dev/null 2>&1; then
        ss -H -ltn 2>/dev/null | awk '{print $4}' | grep -E "[:.]$p\$" >/dev/null && return 0
    fi
    if command -v docker >/dev/null 2>&1; then
        docker ps --format '{{.Ports}}' 2>/dev/null | grep -E "[:.]$p->" >/dev/null && return 0
    fi
    return 1
}

container_owned_by() { # <name> -> compose project label of an existing container, rc 1 if none
    docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$1" || return 1
    docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$1" 2>/dev/null || true
}

# Only reuse a busy port if our container actually publishes it.
check_host_port() {
    local owner reply
    while :; do
        if [[ "$CFG_PORT" =~ ^[0-9]{1,5}$ ]] && (( 10#$CFG_PORT >= 1 && 10#$CFG_PORT <= 65535 )); then
            CFG_PORT=$((10#$CFG_PORT))
            if ! port_in_use "$CFG_PORT"; then return 0; fi
            owner="$(container_owned_by "$CFG_CONTAINER" || true)"
            if [ -n "$owner" ] && [ "$owner" = "$CFG_PROJECT" ] &&
                docker inspect -f '{{range $p, $bindings := .NetworkSettings.Ports}}{{range $bindings}}{{println .HostPort}}{{end}}{{end}}' "$CFG_CONTAINER" 2>/dev/null |
                    grep -Fx "$CFG_PORT" >/dev/null; then
                log "  port $CFG_PORT: published by this project's container (will be recreated)"
                return 0
            fi
            if [ "$NONINTERACTIVE" = 1 ] || [ "$MODE" = check ] || [ "$DRY_RUN" = 1 ]; then
                die "port $CFG_PORT is in use — choose another port with --port <number>"
            fi
            warn "port $CFG_PORT is in use"
        else
            if [ "$NONINTERACTIVE" = 1 ] || [ "$MODE" = check ] || [ "$DRY_RUN" = 1 ]; then
                die "port must be an integer 1-65535"
            fi
            warn "enter a port from 1 to 65535"
        fi
        require_tty
        printf 'Choose another HTTP port (1-65535): ' >&"$TTY_WR"
        IFS= read -r reply <&"$TTY_RD" || die "no replacement port supplied — retry with --port <number>"
        CFG_PORT="$reply"
    done
}

preflight() {
    local need_free_gib arch probe_dir avail_kb avail_gib owner other running
    step "preflight"
    arch="$(uname -m)"
    [ "$arch" = "aarch64" ] || warn "host arch is '$arch': the release image is linux/arm64 (Jetson AGX Thor) — it will not run here"
    command -v docker >/dev/null 2>&1 || die "docker not found — install Docker (remediation: see README 'Requirements')"
    docker info >/dev/null 2>&1 || die "docker daemon not reachable (remediation: start dockerd / add your user to the docker group)"
    docker info --format '{{json .Runtimes}}' | grep -q '"nvidia"' || die "NVIDIA container runtime not registered — configure it with sudo nvidia-ctk runtime configure --runtime=docker, then restart Docker when safe"
    docker compose version >/dev/null 2>&1 || die "docker compose v2 plugin not found (remediation: install docker-compose-plugin)"
    command -v curl >/dev/null 2>&1 || die "curl not found"
    command -v sha256sum >/dev/null 2>&1 || die "sha256sum not found"
    if [ -z "$CFG_TOKEN" ] || [ "$CFG_TOKEN_SOURCE" != "preserved" ]; then
        command -v openssl >/dev/null 2>&1 || die "openssl not found (needed for the 256-bit API token)"
    fi
    need_json_tool
    if command -v nvidia-smi >/dev/null 2>&1; then
        log "  gpu: nvidia-smi present"
    else
        warn "nvidia-smi not found — GPU access not verified (expected on Jetson AGX Thor)"
    fi
    # Disk space against the manifest budget.
    need_free_gib="$(m_get ".releases[\"$CFG_RELEASE\"].disk.min_free_gib" releases "$CFG_RELEASE" disk min_free_gib)"
    probe_dir="${CFG_DIR:-$PWD}"
    [ -d "$probe_dir" ] || probe_dir="$(dirname "$probe_dir")"
    [ -d "$probe_dir" ] || probe_dir="$PWD"
    avail_kb="$(df -Pk "$probe_dir" | awk 'NR==2 {print $4}')"
    avail_gib=$(( avail_kb / 1024 / 1024 ))
    if [ "$avail_gib" -lt "${need_free_gib%.*}" ] 2>/dev/null; then
        die "insufficient disk: $avail_gib GiB available at $probe_dir, manifest budget for release $CFG_RELEASE is ${need_free_gib} GiB (weights + image + temp headroom)"
    fi
    log "  disk: ${avail_gib} GiB free at $probe_dir (budget ${need_free_gib} GiB)"
    # Port / container name.
    check_host_port
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$CFG_CONTAINER"; then
        owner="$(container_owned_by "$CFG_CONTAINER" || true)"
        if [ -n "$owner" ] && [ "$owner" = "$CFG_PROJECT" ]; then
            log "  container name $CFG_CONTAINER: owned by this project (recreate on up)"
        else
            die "container name '$CFG_CONTAINER' exists but belongs to compose project '$owner' (remediation: --container-name or --project-name)"
        fi
    fi
    # GPU contention: never stop foreign services, just warn.
    running="$(docker ps --format '{{.Names}}' 2>/dev/null || true)"
    for other in efestoai-qwen4 efestoai-agx-thor-qwen4 efestoai-thor-qwen4 qwen4; do
        if [ "$other" != "$CFG_CONTAINER" ] && printf '%s\n' "$running" | grep -qx "$other"; then
            warn "container '$other' is running — unified memory is shared on Thor (not stopped automatically)"
        fi
    done
    log "  preflight: ok ($WARN_COUNT warning(s) so far)"
}

# Existing installs keep their directory and Docker identity across the GitHub rename.
is_install_dir() {
    [ -f "$(state_file "$1")" ] || { [ -f "$(env_file "$1")" ] && [ -f "$1/docker-compose.yml" ]; }
}

select_install_dir() {
    if [ -n "$DIR_OPT" ]; then
        CFG_DIR="$(norm_dir "$DIR_OPT" "$PWD")"
    elif is_install_dir "$DEF_DIR" && is_install_dir "$LEGACY_DIR"; then
        die "both $DEF_DIR and $LEGACY_DIR contain installations; select one with --dir"
    elif is_install_dir "$LEGACY_DIR"; then
        CFG_DIR="$(norm_dir "$LEGACY_DIR" "$PWD")"
        log "Reusing existing installation at $CFG_DIR (legacy directory name)"
    fi
}

# --- config assembly --------------------------------------------------------------------------
apply_options_to_config() { # flags win over state/defaults; validates everything
    [ -n "$DIR_OPT" ] && CFG_DIR="$(norm_dir "$DIR_OPT" "$PWD")"
    if [ -n "$CONTAINER_OPT" ]; then validate_name "$CONTAINER_OPT"; CFG_CONTAINER="$CONTAINER_OPT"; fi
    if [ -n "$PROJECT_OPT" ]; then validate_name "$PROJECT_OPT"; CFG_PROJECT="$PROJECT_OPT"; fi
    if [ -n "$ALIAS_OPT" ]; then CFG_ALIAS="$ALIAS_OPT"; fi
    if [ -n "$PORT_OPT" ]; then validate_port "$PORT_OPT"; CFG_PORT=$((10#$PORT_OPT)); fi
    if [ -n "$BIND_OPT" ]; then validate_bind "$BIND_OPT"; CFG_BIND="$BIND_OPT"; fi
    if [ -n "$SLOTS_OPT" ]; then validate_slots "$SLOTS_OPT"; CFG_SLOTS=$((10#$SLOTS_OPT)); fi
    if [ -n "$MODELS_DIR_OPT" ]; then
        CFG_MODELS_DIR="$(norm_dir "$MODELS_DIR_OPT" "${CFG_DIR:-$PWD}")"
    fi
    [ -n "$CFG_DIR" ] || CFG_DIR="$(norm_dir "$DEF_DIR" "$PWD")"
    [ -n "$CFG_CONTAINER" ] || CFG_CONTAINER="$DEF_CONTAINER"
    [ -n "$CFG_PROJECT" ] || CFG_PROJECT="$DEF_PROJECT"
    [ -n "$CFG_ALIAS" ] || CFG_ALIAS="$DEF_ALIAS"
    [ -n "$CFG_PORT" ] || CFG_PORT="$DEF_PORT"
    [ -n "$CFG_BIND" ] || CFG_BIND="$DEF_BIND"
    [ -n "$CFG_SLOTS" ] || CFG_SLOTS="$DEF_SLOTS"
    [ -n "$CFG_MODELS_DIR" ] || CFG_MODELS_DIR="$(norm_dir ./models "$CFG_DIR")"
    validate_name "$CFG_CONTAINER"
    validate_name "$CFG_PROJECT"
    validate_port "$CFG_PORT"
    validate_bind "$CFG_BIND"
    validate_slots "$CFG_SLOTS"
}

# Resolve the variant-specific Pico knobs from the manifest (single source of truth).
resolve_variant_knobs() {
    local known
    CFG_VARIANT="${CFG_VARIANT:-$DEF_VARIANT}"
    variant_supported "$CFG_VARIANT" || {
        known="$(m_list '.drafter_variants | keys_unsorted[]' drafter_variants | tr '\n' ' ')"
        die "drafter variant '$CFG_VARIANT' is not supported by release $CFG_RELEASE (known: ${known% }) — no silent fallback"
    }
    CFG_DRAFTER_CKPT="$(drafter_checkpoint_for "$CFG_VARIANT")"
    [ -n "$CFG_DRAFTER_CKPT" ] && [ "$CFG_DRAFTER_CKPT" != "null" ] ||
        die "release $CFG_RELEASE does not map drafter '$CFG_VARIANT' to a checkpoint (incomplete manifest)"
    CFG_DF2_NVFP4="$(variant_field "$CFG_VARIANT" pico_df2_nvfp4)"
    CFG_DF2_LMHEAD_NVFP4="$(variant_field "$CFG_VARIANT" pico_df2_lm_head_nvfp4)"
    ROLE_BASE_MODEL="$(release_required base)"
    # T02: null/"null" on v0.14 candidate releases (the engine removed
    # --lora; write_env then emits a retirement comment instead of the
    # PICO_LORA_DIR line — the LoRA checkpoint stays on disk for rollback).
    ROLE_LORA_MODEL="$(release_required lora)"
}

# --- lock -----------------------------------------------------------------------------------------
acquire_lock() {
    local base="${CFG_DIR:-$WORK_DIR}" pid alive
    mkdir -p "$base" 2>/dev/null || die "cannot create installation directory $base"
    LOCK_DIR="$base/.installer.lock.d"
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || echo 0)"
        alive=0
        [ "$pid" != 0 ] && kill -0 "$pid" 2>/dev/null && alive=1
        if [ "$alive" = 1 ]; then
            die "another install.sh run holds the lock ($LOCK_DIR, pid $pid)"
        fi
        warn "removing stale lock ($LOCK_DIR, pid ${pid:-?} not running)"
        rm -rf "$LOCK_DIR"
        mkdir "$LOCK_DIR" || die "cannot acquire lock $LOCK_DIR"
    fi
    printf '%s\n' "$$" > "$LOCK_DIR/pid"
    # shellcheck disable=SC2064
    trap "rm -rf '$LOCK_DIR'" EXIT
}

on_interrupt() {
    printf '\nERROR: interrupted — state is consistent; re-run to resume (downloads resume, config unchanged until written).\n' >&2
    exit 130
}

# --- mode: check ----------------------------------------------------------------------------------
run_check() {
    step "check (non-mutating)"
    preflight
    if [ -f "$(state_file "$CFG_DIR")" ]; then
        log "  existing install: release $(state_get RELEASE), drafter $(state_get DRAFTER), slots $(state_get SLOTS),"
        log "                    container $(state_get CONTAINER_NAME), project $(state_get PROJECT_NAME), port $(state_get BIND):$(state_get PORT)"
    else
        log "  no existing install at $CFG_DIR (a fresh install would create it)"
    fi
    step "models required by release $CFG_RELEASE / variant $CFG_VARIANT:"
    local name rev dir marker state
    for name in $(required_models); do
        rev="$(release_model_from "$CFG_RELEASE" "$name" revision)"
        dir="$CFG_MODELS_DIR/$name"
        marker=""
        [ -f "$dir/.installer-revision" ] && marker="$(cat "$dir/.installer-revision")"
        [ -z "$marker" ] && [ -f "$dir/.pico-revision" ] && marker="$(cat "$dir/.pico-revision")"
        if [ "$marker" = "$rev" ]; then
            state="present (pinned revision ok)"
        elif [ -d "$dir" ]; then
            state="partial/drifted (marker '${marker:0:12}' != pin '${rev:0:12}')"
        else
            state="missing — would download"
        fi
        log "    $name: $state"
    done
    if has_subspace_asset; then
        local sub_dest sub_sha
        sub_dest="$(release_subspace_field dest)"
        sub_sha="$(release_subspace_field sha256)"
        if [ -f "$CFG_MODELS_DIR/$sub_dest" ] && [ "$(sha_of "$CFG_MODELS_DIR/$sub_dest")" = "$sub_sha" ]; then
            log "    subspace asset ($sub_dest): present (sha256 verified)"
        else
            log "    subspace asset ($sub_dest): missing/drifted — would download (release asset)"
        fi
    else
        log "    subspace asset: n/a (pre-v0.14 release — LoRA abliteration)"
    fi
    step "image:"
    if docker image inspect "$CFG_IMAGE" >/dev/null 2>&1; then
        log "    $CFG_IMAGE: present locally"
    else
        log "    $CFG_IMAGE: would be pulled by digest"
    fi
    log "check: done ($WARN_COUNT warning(s))"
}

# --- interactive first-install questionnaire -------------------------------------------------------
interactive_setup() {
    local proj_def
    log ""
    log "EfestoAI AGX Thor Qwen4 — installer (release $CFG_RELEASE)"
    ask CFG_DIR "Installation directory" "$CFG_DIR"
    CFG_DIR="$(norm_dir "$CFG_DIR" "$PWD")"
    # Prompt default = the configured/default project name (DEF_PROJECT or
    # --project-name); the dir-basename heuristic is only a fallback so two
    # untouched defaults still diverge per install directory.
    proj_def="$CFG_PROJECT"
    [ -n "$proj_def" ] || proj_def="$(basename "$CFG_DIR" | tr '[:upper:].' '[:lower:]-')"
    ask CFG_CONTAINER "Container name" "$CFG_CONTAINER"
    ask CFG_PROJECT "Compose project name" "$proj_def"
    ask CFG_ALIAS "API model alias" "$CFG_ALIAS"
    ask CFG_PORT "Host HTTP port" "$CFG_PORT"
    if [ "$NONINTERACTIVE" = 0 ]; then
        check_host_port
        PORT_OPT="$CFG_PORT"
    fi
    ask CFG_BIND "Host bind (0.0.0.0 = all interfaces; 127.0.0.1 = local only)" "$CFG_BIND"
    menu_slots "$CFG_SLOTS"
    menu_drafter "$CFG_VARIANT"
}

# --- flows -------------------------------------------------------------------------------------------
state_variant_or_default() {
    local v
    v="$(state_get DRAFTER)"
    if [ -n "$v" ] && variant_supported "$v"; then printf '%s' "$v"; else printf '%s' "$DEF_VARIANT"; fi
}

do_install() {
    local resync=0 name
    local o_port o_slots o_variant o_bind o_alias o_container o_project o_models
    if load_state "$CFG_DIR" 2>/dev/null; then
        resync=1
        step "existing install found at $CFG_DIR (release ${CFG_RELEASE:-unknown}) — idempotent resync"
        o_port="$(state_get PORT)"; o_slots="$(state_get SLOTS)"; o_variant="$(state_get DRAFTER)"
        o_bind="$(state_get BIND)"; o_alias="$(state_get ALIAS)"; o_container="$(state_get CONTAINER_NAME)"
        o_project="$(state_get PROJECT_NAME)"; o_models="$(state_get MODELS_DIR)"
        apply_options_to_config   # flags win over the state
        [ -n "$DRAFTER_OPT" ] && CFG_VARIANT="$DRAFTER_OPT"
        [ -n "$CFG_VARIANT" ] || CFG_VARIANT="$(state_variant_or_default)"
        if [ "$NONINTERACTIVE" != 1 ] && [ "$ASSUME_YES" != 1 ]; then
            if [ "$CFG_PORT" != "$o_port" ] || [ "$CFG_SLOTS" != "$o_slots" ] || \
               [ "$CFG_VARIANT" != "$o_variant" ] || [ "$CFG_BIND" != "$o_bind" ] || \
               [ "$CFG_ALIAS" != "$o_alias" ] || [ "$CFG_CONTAINER" != "$o_container" ] || \
               [ "$CFG_PROJECT" != "$o_project" ] || [ "$CFG_MODELS_DIR" != "$o_models" ]; then
                log ""
                log "Changes requested vs the existing install: port $o_port -> $CFG_PORT, slots $o_slots -> $CFG_SLOTS,"
                log "drafter $o_variant -> $CFG_VARIANT, bind $o_bind -> $CFG_BIND, alias $o_alias -> $CFG_ALIAS"
                confirm "Apply these changes to the existing install?" || { log "aborted (nothing changed)"; exit 0; }
            fi
        fi
    elif [ -f "$(env_file "$CFG_DIR")" ]; then
        adopt_legacy_install
    else
        step "fresh install into $CFG_DIR"
        interactive_setup
        apply_options_to_config
    fi
    [ -n "$DRAFTER_OPT" ] && CFG_VARIANT="$DRAFTER_OPT"
    resolve_variant_knobs
    ensure_image_meta
    resolve_token
    case "$CFG_BIND" in
        127.0.0.1|localhost) ;;
        *) [ -n "$CFG_TOKEN" ] || die "bind '$CFG_BIND' is non-loopback (LAN) but no API token is set — provide one (--api-key-file / tty) or use --bind 127.0.0.1" ;;
    esac
    preflight
    if [ "$resync" != 1 ] && [ "$NONINTERACTIVE" != 1 ] && [ "$ASSUME_YES" != 1 ]; then
        log ""
        log "Plan: release $CFG_RELEASE, container $CFG_CONTAINER, $CFG_BIND:$CFG_PORT,"
        log "      slots $CFG_SLOTS, drafter $CFG_VARIANT, models -> $CFG_MODELS_DIR"
        confirm "Proceed?" || { log "aborted (nothing changed)"; exit 0; }
    fi
    acquire_lock
    trap on_interrupt INT TERM
    mkdir -p "$CFG_DIR" "$CFG_MODELS_DIR"
    ensure_image
    write_env
    write_key_file
    cp "$COMPOSE_SRC" "$CFG_DIR/docker-compose.yml"
    cp "$MANIFEST_FILE" "$CFG_DIR/install-manifest.json"
    for name in $(required_models); do
        ensure_model "$name"
    done
    maybe_ensure_subspace
    if [ "$NO_START" = 1 ]; then
        log "--no-start: configuration prepared; service NOT started. Start it with:"
        log "  cd $CFG_DIR && docker compose up -d"
        save_state
        summary
        return 0
    fi
    compose_up
    wait_healthy
    smoke
    save_state
    summary
}

adopt_legacy_install() {
    step "legacy install detected at $CFG_DIR (no .installer-state) — adopting and migrating"
    local img bind port cname mdir d2 v ckpt al sl
    # NOTE: the captured legacy image tag is informational only — every
    # installer-managed run resolves the image from the manifest (stable
    # release, digest-pinned) via ensure_image_meta, so a legacy pin such as
    # :runtime migrates to the current release digest on the first resync.
    # This is intentional: installer-managed installs follow the manifest.
    img="$(env_get EFESTOAI_IMAGE)";   [ -n "$img" ]  || img="$(env_get PICO_IMAGE)"
    bind="$(env_get EFESTOAI_BIND)";   [ -n "$bind" ] || bind="$(env_get PICO_BIND)"
    port="$(env_get EFESTOAI_PORT)";   [ -n "$port" ] || port="$(env_get PICO_PORT)"
    cname="$(env_get EFESTOAI_CONTAINER_NAME)"; [ -n "$cname" ] || cname="$(env_get PICO_CONTAINER_NAME)"
    mdir="$(env_get EFESTOAI_MODELS_DIR)"; [ -n "$mdir" ] || mdir="$(env_get PICO_MODELS_DIR)"
    [ -n "$img" ] && CFG_IMAGE="$img"
    # An unconfigured legacy checkout used the old localhost-only default.
    # Retain it unless the user explicitly requests a different bind.
    if [ -n "$BIND_OPT" ]; then
        CFG_BIND="$BIND_OPT"
    else
        CFG_BIND="${bind:-127.0.0.1}"
    fi
    [ -n "$port" ] && CFG_PORT="$port"
    [ -n "$cname" ] && CFG_CONTAINER="$cname"
    if [ -n "$mdir" ]; then
        case "$mdir" in
            /*) CFG_MODELS_DIR="$mdir" ;;
            *) CFG_MODELS_DIR="$(norm_dir "$mdir" "$PWD")" ;;
        esac
    else
        CFG_MODELS_DIR="$(norm_dir ./models "$CFG_DIR")"
    fi
    al="$(env_get PICO_ALIAS)"; [ -n "$al" ] && CFG_ALIAS="$al"
    sl="$(env_get PICO_MAX_SLOTS)"; [ -n "$sl" ] && CFG_SLOTS="$sl"
    [ -n "$CFG_PROJECT" ] || CFG_PROJECT="$DEF_PROJECT"
    validate_name "$CFG_CONTAINER"; validate_name "$CFG_PROJECT"
    validate_port "$CFG_PORT"; validate_bind "$CFG_BIND"; validate_slots "$CFG_SLOTS"
    # Infer the drafter variant from PICO_DFLASH2_DIR (checkpoint basename).
    d2="$(env_get PICO_DFLASH2_DIR)"
    d2="${d2#/models/}"
    for v in $(m_list '.drafter_variants | keys_unsorted[]' drafter_variants); do
        ckpt="$(variant_checkpoint "$v")"
        if [ "$ckpt" = "$d2" ]; then
            CFG_VARIANT="$v"
            break
        fi
    done
    [ -n "$CFG_VARIANT" ] || CFG_VARIANT="$(state_variant_or_default)"
    if [ "$NONINTERACTIVE" != 1 ] && [ "$ASSUME_YES" != 1 ]; then
        log "Migration plan: image='${CFG_IMAGE:-<release digest>}' bind=$CFG_BIND port=$CFG_PORT"
        log "                container=$CFG_CONTAINER slots=$CFG_SLOTS drafter=$CFG_VARIANT"
        confirm "Migrate this install to the installer-managed layout?" || { log "aborted"; exit 0; }
    fi
}

version_lt() { # <a> <b> -> rc 0 when a < b (sort -V)
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]
}

validate_manifest_for_target() {
    local v f
    for f in image_repo image_digest image_tag; do
        v="$(m_get ".releases[\"$CFG_RELEASE\"].$f" releases "$CFG_RELEASE" "$f")"
        [ -n "$v" ] && [ "$v" != "null" ] || die "release $CFG_RELEASE incomplete: missing .$f"
    done
    # Same role rules as validate_manifest (T02): base always, lora only for
    # pre-v0.14 releases, subspace asset validated when declared.
    v="$(m_get ".releases[\"$CFG_RELEASE\"].required_models.base" releases "$CFG_RELEASE" required_models base)"
    [ -n "$v" ] && [ "$v" != "null" ] || die "release $CFG_RELEASE incomplete: missing required_models.base"
    if ! has_subspace_asset; then
        v="$(m_get ".releases[\"$CFG_RELEASE\"].required_models.lora" releases "$CFG_RELEASE" required_models lora)"
        [ -n "$v" ] && [ "$v" != "null" ] || die "release $CFG_RELEASE incomplete: missing required_models.lora"
    fi
    ROLE_BASE_MODEL="$(release_required base)"
    ROLE_LORA_MODEL="$(release_required lora)"
}

do_update() {
    local had_state=0 current="" target name f
    if load_state "$CFG_DIR" 2>/dev/null; then
        had_state=1
        current="$CFG_RELEASE"
        apply_options_to_config   # flags win over the state
    elif [ -f "$(env_file "$CFG_DIR")" ]; then
        apply_options_to_config
        adopt_legacy_install
    else
        warn "no installation at $CFG_DIR — running a fresh install instead of --update"
        do_install
        return 0
    fi
    if [ -n "$TARGET_VERSION" ]; then
        target="$TARGET_VERSION"
    else
        target="$(m_get '.stable' stable)"
    fi
    CFG_RELEASE="$target"
    validate_manifest_for_target
    if [ "$had_state" = 1 ] && [ "$current" = "$target" ]; then
        log "already at release $target — no-op (service not restarted; use --version <other> to change release)"
        return 0
    fi
    if [ "$had_state" = 1 ] && version_lt "$target" "$current"; then
        warn "downgrade: $current -> $target (explicit --version)"
    fi
    step "update: ${current:-<none>} -> $target"
    [ -n "$DRAFTER_OPT" ] && CFG_VARIANT="$DRAFTER_OPT"
    resolve_variant_knobs
    ensure_image_meta
    resolve_token
    case "$CFG_BIND" in
        127.0.0.1|localhost) ;;
        *) [ -n "$CFG_TOKEN" ] || die "bind '$CFG_BIND' is non-loopback but no API token is set" ;;
    esac
    preflight
    if [ "$NONINTERACTIVE" != 1 ] && [ "$ASSUME_YES" != 1 ]; then
        log ""
        log "Update plan: ${current:-<none>} -> $target (image $CFG_IMAGE), drafter $CFG_VARIANT, slots $CFG_SLOTS"
        confirm "Proceed?" || { log "aborted (nothing changed)"; exit 0; }
    fi
    acquire_lock
    trap on_interrupt INT TERM
    do_update_body
}

do_update_body() {
    local ts backup old_image name f
    ts="$(date -u +%Y%m%dT%H%M%SZ)"
    backup="$CFG_DIR/backups/$ts"
    mkdir -p "$backup"
    for f in .env docker-compose.yml install-manifest.json .installer-state secrets/api-key; do
        [ -e "$CFG_DIR/$f" ] && cp -p "$CFG_DIR/$f" "$backup/"
    done
    log "backup: $backup"
    # 1. Fetch/verify the NEW artifacts and weights BEFORE stopping the service.
    cp "$COMPOSE_SRC" "$CFG_DIR/docker-compose.yml"
    cp "$MANIFEST_FILE" "$CFG_DIR/install-manifest.json"
    for name in $(required_models); do
        ensure_model "$name"
    done
    maybe_ensure_subspace
    ensure_image
    # 2. Write the new .env (token/config/custom keys preserved), then recreate.
    # The backup holds only files that existed pre-update (a state-only dir
    # has no .env): || true keeps pipefail+set -e from exiting silently here.
    old_image="$(sed -n 's/^EFESTOAI_IMAGE=//p' "$backup/.env" 2>/dev/null | tail -1 || true)"
    write_env
    write_key_file
    if [ "$NO_START" = 1 ]; then
        log "--no-start: new configuration is on disk; the RUNNING service was not touched."
        log "  Apply it with: cd $CFG_DIR && docker compose up -d"
        save_state
        return 0
    fi
    if ! (cd "$CFG_DIR" && docker compose up -d); then
        warn "compose up failed — rolling back"
        restore_backup "$backup"
        (cd "$CFG_DIR" && docker compose up -d) || true
        wait_healthy || warn "rollback health check did not converge — inspect logs"
        die "update to $CFG_RELEASE failed (rolled back to ${old_image:-the previous configuration})"
    fi
    if ! wait_healthy; then
        warn "health failed after update — rolling back"
        restore_backup "$backup"
        (cd "$CFG_DIR" && docker compose up -d) || true
        wait_healthy || warn "rollback health check did not converge — inspect logs"
        die "update to $CFG_RELEASE failed health/smoke (rolled back)"
    fi
    smoke
    save_state
    summary
}

restore_backup() {
    local backup="$1" f
    for f in .env docker-compose.yml install-manifest.json .installer-state secrets/api-key; do
        [ -e "$backup/$f" ] && cp -p "$backup/$f" "$CFG_DIR/$f"
    done
    log "restored configuration from $backup"
    load_state "$CFG_DIR" 2>/dev/null || true
}

do_configure() {
    # Capture the CURRENT (pre-flag) values for the change detection: they
    # must be read BEFORE apply_options_to_config merges the flags into the
    # state, otherwise `--configure --slots N` would always look like a
    # no-change.
    local cur_variant="" cur_slots="" cur_port="" cur_bind="" cur_alias=""
    if load_state "$CFG_DIR" 2>/dev/null; then
        cur_variant="$(state_variant_or_default)"
        cur_slots="$(state_get SLOTS)"; [ -n "$cur_slots" ] || cur_slots="$DEF_SLOTS"
        cur_port="$(state_get PORT)"; [ -n "$cur_port" ] || cur_port="$DEF_PORT"
        cur_bind="$CFG_BIND"
        cur_alias="$(state_get ALIAS)"; [ -n "$cur_alias" ] || cur_alias="$DEF_ALIAS"
        apply_options_to_config   # flags win over the state
    elif [ -f "$(env_file "$CFG_DIR")" ]; then
        cur_variant="$(state_variant_or_default)"
        cur_slots="$CFG_SLOTS"; cur_port="$CFG_PORT"
        cur_bind="$CFG_BIND"; cur_alias="$CFG_ALIAS"
        apply_options_to_config
        adopt_legacy_install
    else
        die "--configure: no installation at $CFG_DIR (run a plain install first)"
    fi
    resolve_variant_knobs
    if [ "$NONINTERACTIVE" != 1 ] && [ "$ASSUME_YES" != 1 ]; then
        log ""
        log "Reconfigure $CFG_DIR (Enter keeps the current value)"
        ask CFG_ALIAS "API model alias" "$CFG_ALIAS"
        ask CFG_PORT "Host HTTP port" "$CFG_PORT"
        check_host_port
        ask CFG_BIND "Host bind" "$CFG_BIND"
        menu_slots "$CFG_SLOTS"
        menu_drafter "$cur_variant"
    else
        [ -n "$DRAFTER_OPT" ] && CFG_VARIANT="$DRAFTER_OPT"
    fi
    validate_port "$CFG_PORT"; validate_bind "$CFG_BIND"; validate_slots "$CFG_SLOTS"
    resolve_variant_knobs
    resolve_token
    case "$CFG_BIND" in
        127.0.0.1|localhost) ;;
        *) [ -n "$CFG_TOKEN" ] || die "bind '$CFG_BIND' is non-loopback but no API token is set" ;;
    esac
    preflight
    local changed=0 name f ts backup
    [ "$CFG_VARIANT" != "$cur_variant" ] && changed=1
    [ "$CFG_SLOTS" != "$cur_slots" ] && changed=1
    [ "$CFG_PORT" != "$cur_port" ] && changed=1
    [ "$CFG_BIND" != "$cur_bind" ] && changed=1
    [ "$CFG_ALIAS" != "$cur_alias" ] && changed=1
    if [ "$changed" = 0 ]; then
        log "nothing to reconfigure (drafter '$CFG_VARIANT', slots $CFG_SLOTS unchanged) — no restart"
        return 0
    fi
    if [ "$NONINTERACTIVE" != 1 ] && [ "$ASSUME_YES" != 1 ]; then
        log ""
        log "Reconfigure: drafter $cur_variant -> $CFG_VARIANT, slots $cur_slots -> $CFG_SLOTS,"
        log "             alias $CFG_ALIAS, $CFG_BIND:$CFG_PORT"
        confirm "Proceed?" || { log "aborted (nothing changed)"; exit 0; }
    fi
    acquire_lock
    trap on_interrupt INT TERM
    ts="$(date -u +%Y%m%dT%H%M%SZ)"
    backup="$CFG_DIR/backups/$ts"
    mkdir -p "$backup"
    for f in .env docker-compose.yml install-manifest.json .installer-state secrets/api-key; do
        [ -e "$CFG_DIR/$f" ] && cp -p "$CFG_DIR/$f" "$backup/"
    done
    # Download/verify BEFORE stopping the service (previously downloaded
    # drafters are kept, never pruned).
    for name in $(required_models); do
        ensure_model "$name"
    done
    maybe_ensure_subspace
    ensure_image
    write_env
    write_key_file
    cp "$COMPOSE_SRC" "$CFG_DIR/docker-compose.yml"
    cp "$MANIFEST_FILE" "$CFG_DIR/install-manifest.json"
    if [ "$NO_START" = 1 ]; then
        log "--no-start: configuration written; the RUNNING service keeps the old config until"
        log "  cd $CFG_DIR && docker compose up -d"
        save_state
        return 0
    fi
    if ! (cd "$CFG_DIR" && docker compose up -d); then
        warn "compose up failed — rolling back"
        restore_backup "$backup"
        (cd "$CFG_DIR" && docker compose up -d) || true
        wait_healthy || warn "rollback health did not converge"
        die "reconfigure failed (rolled back)"
    fi
    if ! wait_healthy; then
        warn "health failed — rolling back"
        restore_backup "$backup"
        (cd "$CFG_DIR" && docker compose up -d) || true
        wait_healthy || warn "rollback health did not converge"
        die "reconfigure failed health/smoke (rolled back)"
    fi
    smoke
    save_state
    summary
}

# --- dry-run plan -----------------------------------------------------------------------------------
run_dry_plan() {
    local name
    step "dry-run (non-mutating): mode=$MODE release=${CFG_RELEASE:-?}"
    preflight
    resolve_variant_knobs
    ensure_image_meta
    resolve_token
    for name in $(required_models); do
        ensure_model "$name"
    done
    maybe_ensure_subspace
    ensure_image
    if [ "$MODE" = update ] || [ "$MODE" = configure ]; then
        log "  [dry-run] would back up config, recreate the service, health + smoke"
    elif [ "$NO_START" = 1 ]; then
        log "  [dry-run] would write config and stop there (--no-start)"
    else
        log "  [dry-run] would write .env/compose/manifest/state into $CFG_DIR and start the service"
    fi
    summary
}

# Show only a new credential, directly to a real terminal, after success.
show_new_api_key() {
    [ "$NONINTERACTIVE" = 0 ] && [ "$ASSUME_YES" = 0 ] && [ "$DRY_RUN" = 0 ] || return 0
    case "$CFG_TOKEN_SOURCE" in
        generated|"generated (rotated)") ;;
        *) return 0 ;;
    esac
    [ -n "$CFG_TOKEN" ] || return 0
    open_tty || return 0
    [ -t "$TTY_WR" ] || return 0
    printf '\nAPI key (shown once; keep private): %s\nRetrieve later: cat %q\n' "$CFG_TOKEN" "$(key_file_path)" >&"$TTY_WR" || true
    CFG_TOKEN_SOURCE="displayed"
}

# --- main ---------------------------------------------------------------------------------------------
main() {
    parse_args "$@"
    resolve_source
    # Initial config assembly: defaults + flags; state (when present) fills the
    # rest and flags still win (re-applied after load_state).
    select_install_dir
    apply_options_to_config
    if load_state "$CFG_DIR" 2>/dev/null; then
        apply_options_to_config
        if [ "$MODE" = install ] && [ -n "$TARGET_VERSION" ]; then
            MODE="update"   # --version on an existing install => update
        fi
    fi
    [ -n "$DRAFTER_OPT" ] && CFG_VARIANT="$DRAFTER_OPT"
    resolve_variant_knobs
    ensure_image_meta   # resolves image/digest for the selected release (no pull)
    if [ "$DO_CHECK" = 1 ]; then
        run_check
        return 0
    fi
    if [ "$DRY_RUN" = 1 ]; then
        run_dry_plan
        return 0
    fi
    case "$MODE" in
        update) do_update ;;
        configure) do_configure ;;
        *) do_install ;;
    esac
    show_new_api_key
}

main "$@"
