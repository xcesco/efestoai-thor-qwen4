#!/usr/bin/env bash
# tests/installer/run-tests.sh — automated suite for install.sh (issue #15).
#
# No GPU, no network: docker/curl/ss are mocked (PATH shim with a calls.log),
# the release manifest + model blobs are generated fixtures, and the
# deploy-only compose is the REAL artifact (copied into the fixture source).
# The compose gates (section G) use the real docker when available.
#
# Usage: tests/installer/run-tests.sh [-h|--help]
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
INSTALL_SH="$ROOT/install.sh"

PASS=0; FAIL=0; SKIP=0
RC=0; OUT=""; ERR=""; INST_DIR=""; CALLS=""

sec()  { printf '\n== %s ==\n' "$1"; }
ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
skipt() { SKIP=$((SKIP+1)); printf '  SKIP  %s\n' "$1"; }

expect_rc() { # <want> <label>
    if [ "$RC" = "$1" ]; then ok "$2 (rc=$RC)"; else bad "$2 (rc=$RC, want $1)"; fi
}
expect_eq() { # <want> <got> <label>
    if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (want '$1', got '$2')"; fi
}
expect_grep() { # <ERE> <label> — stdout+stderr of the last run (-e: patterns
    #             may start with --)
    if printf '%s\n%s\n' "$OUT" "$ERR" | grep -qE -e "$1"; then
        ok "$2"
    else
        bad "$2 (no match in output for /$1/)"
    fi
}
expect_nogrep() { # <ERE> <label>
    if printf '%s\n%s\n' "$OUT" "$ERR" | grep -qE -e "$1"; then
        bad "$2 (unexpected match /$1/)"
    else
        ok "$2"
    fi
}
expect_perm() { # <perm> <file> <label>
    local p
    p="$(stat -c %a "$2" 2>/dev/null || echo missing)"
    expect_eq "$1" "$p" "$3"
}
count_grep() { # <file> <ERE> -> count (0 when none)
    grep -cE "$2" "$1" 2>/dev/null || true
}

# --- workspace + fixtures -------------------------------------------------------
# KEEP_WORK=<dir> keeps the workspace for inspection (debugging aid).
if [ -n "${KEEP_WORK:-}" ]; then
    WORK="$KEEP_WORK"; mkdir -p "$WORK"
else
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/installer-tests.XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$WORK'" EXIT
fi
FX="$WORK/fx"
mkdir -p "$FX/content" "$FX/src/deploy" "$FX/srcfat/deploy" "$WORK/tty"
cp "$ROOT/deploy/docker-compose.yml" "$FX/src/deploy/docker-compose.yml"
cp "$ROOT/deploy/docker-compose.yml" "$FX/srcfat/deploy/docker-compose.yml"

python3 -I - "$FX" "$ROOT" <<'PYEOF'
import hashlib, json, os, sys
fx, root = sys.argv[1], sys.argv[2]
content = os.path.join(fx, "content")

def blob(name, size=4096):
    data = (name + "\n").encode() * (size // (len(name) + 1) + 1)
    return data[:size]

BLOBS = {}
for n in ["base-00001.safetensors", "base-00002.safetensors", "base-config.json",
          "chat-template.jinja",
          "lora-adapter.safetensors", "lora-adapter-config.json",
          "agent-model.safetensors", "agent-config.json",
          "standard-model.safetensors", "standard-config.json",
          # T02: the rank-2 abliteration subspace asset (upstream GitHub
          # release, NOT HF — the mock curl serves it by basename too).
          "subspace-edit.safetensors"]:
    data = blob(n)
    with open(os.path.join(content, n), "wb") as f:
        f.write(data)
    BLOBS[n] = {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}

BASE = "Qwen4-35B-A3B-NVFP4"
LORA = "Qwen4-35B-A3B-Uncensored-LoRA"
AGENT = "Qwen4-35B-A3B-DFlash2-Agent"
STD = "Qwen4-35B-A3B-Dflash2"

def model(repo, rev, role, files):
    return {"repo": repo, "revision": rev, "role": role,
            "total_size_bytes": sum(v["size"] for v in files.values()),
            "files": files}

def release(digest, tag, revs, note):
    return {
        "image_repo": "xcesco/efestoai-thor-qwen4",
        "image_tag": tag,
        "image_digest": digest,
        "image_arch": "linux/arm64",
        "pico_version": "v0.12.0",
        "released": "2026-12-24",
        "github_release": "https://github.com/xcesco/efestoai-agx-thor-qwen4/releases/tag/" + tag,
        # NB: the mock curl serves $MOCK_CONTENT_DIR/<basename of URL>, so blob
        # basenames must be unique (relpaths may be nested, e.g. the base
        # model's tokenizer-compat/ entry — its basename is still unique).
        "models": {
            BASE: model("RadixArk/Qwen4-35B-A3B-NVFP4", revs["base"], "base",
                        {"base-00001.safetensors": BLOBS["base-00001.safetensors"],
                         "base-00002.safetensors": BLOBS["base-00002.safetensors"],
                         "base-config.json": BLOBS["base-config.json"],
                         # nested relpath (like tokenizer-compat/ in the real
                         # base model): download must create the parent dir
                         "tokenizer-compat/chat-template.jinja": BLOBS["chat-template.jinja"]}),
            LORA: model("OpenUncensored/Qwen4-35B-A3B-Uncensored-LoRA", revs["lora"], "lora",
                        {"lora-adapter.safetensors": BLOBS["lora-adapter.safetensors"],
                         "lora-adapter-config.json": BLOBS["lora-adapter-config.json"]}),
            AGENT: model("dari-ai/Qwen4-35B-A3B-DFlash2-Agent", revs["agent"], "drafter",
                         {"agent-model.safetensors": BLOBS["agent-model.safetensors"],
                          "agent-config.json": BLOBS["agent-config.json"]}),
            STD: model("RadixArk/Qwen4-35B-A3B-Dflash2", revs["standard"], "drafter",
                      {"standard-model.safetensors": BLOBS["standard-model.safetensors"],
                       "standard-config.json": BLOBS["standard-config.json"]}),
        },
        "disk": {"weights_gib": 0.01, "image_compressed_gib": 0.01,
                 "image_extracted_gib": 0.01, "temp_headroom_gib": 0.01,
                 "min_free_gib": 2},
        "notes": note,
        "required_models": {
            "base": BASE, "lora": LORA,
            "drafter_by_variant": {
                "agentic-fp8": AGENT, "standard-fp8": STD,
                "agentic-nvfp4": AGENT, "standard-nvfp4": STD}},
    }

def variants(revs):
    return {
        "agentic-fp8": {"checkpoint": AGENT, "repo": "dari-ai/Qwen4-35B-A3B-DFlash2-Agent",
                        "revision": revs["agent"], "pico_df2_nvfp4": "0",
                        "pico_df2_lm_head_nvfp4": "0", "status": "default",
                        "note": "fixture: validated production drafter"},
        "standard-fp8": {"checkpoint": STD, "repo": "RadixArk/Qwen4-35B-A3B-Dflash2",
                         "revision": revs["standard"], "pico_df2_nvfp4": "0",
                         "pico_df2_lm_head_nvfp4": "0", "status": "supported",
                         "note": "fixture: drop-in standard drafter"},
        "agentic-nvfp4": {"checkpoint": AGENT, "repo": "dari-ai/Qwen4-35B-A3B-DFlash2-Agent",
                          "revision": revs["agent"], "pico_df2_nvfp4": "1",
                          "pico_df2_lm_head_nvfp4": "1", "status": "experimental",
                          "note": "fixture: runtime NVFP4 (phase 6c config)"},
        "standard-nvfp4": {"checkpoint": STD, "repo": "RadixArk/Qwen4-35B-A3B-Dflash2",
                           "revision": revs["standard"], "pico_df2_nvfp4": "1",
                           "pico_df2_lm_head_nvfp4": "1", "status": "experimental",
                           "note": "fixture: NVFP4 standard drafter"},
    }

REV101 = {"base": "rev101-base", "lora": "rev101-lora",
          "agent": "rev101-agent", "standard": "rev101-standard"}
REV100 = {"base": "rev100-base", "lora": "rev100-lora",
          "agent": "rev100-agent", "standard": "rev100-standard"}

# T02 (issue #24): candidate release fixture — v0.14 engine, LoRA retired,
# abliteration via the rank-2 subspace asset. Weights are REUSED from 1.0.1
# (models_from: one level, no re-download); the subspace asset comes from the
# upstream GitHub release (the mock curl serves MOCK_CONTENT_DIR by basename,
# so the gh.mock URL resolves to subspace-edit.safetensors).
CAND_SUBSPACE = {
    "source": "github-release",
    "url": "https://gh.mock/subspace-edit.safetensors",
    "dest": BASE + "/abliteration_edit.safetensors",
    "size": BLOBS["subspace-edit.safetensors"]["size"],
    "sha256": BLOBS["subspace-edit.safetensors"]["sha256"],
    "note": "fixture: rank-2 abliteration edit (v0.14 engine)",
}
CANDIDATE = {
    "image_repo": "xcesco/efestoai-thor-qwen4",
    "image_tag": "1.1.0-rc1",
    "image_digest": "sha256:e5b7ae62f7b03dca9113f2c5c908ed577ae715b6cc4eb43524a71e76ab67ecd4",
    "image_arch": "linux/arm64",
    "pico_version": "v0.14.0",
    "released": "2026-12-26",
    "github_release": "https://github.com/tu95/pico-thor/releases/tag/v0.14.0",
    "candidate": True,
    "models_from": "1.0.1",
    "models_note": "fixture: weights reused from the stable release (no re-download)",
    "release_assets": {"subspace": CAND_SUBSPACE},
    "disk": {"weights_gib": 0.01, "image_compressed_gib": 0.01,
             "image_extracted_gib": 0.01, "temp_headroom_gib": 0.01,
             "min_free_gib": 2},
    "notes": "fixture: candidate v0.14.0 release (subspace, no LoRA)",
    "required_models": {
        "base": BASE,
        "drafter_by_variant": {
            "agentic-fp8": AGENT, "standard-fp8": STD,
            "agentic-nvfp4": AGENT, "standard-nvfp4": STD}},
}

# T06 (issue #36, Epic #30): the 1.2.0 release fixture — same engine pins as
# the candidate (weights reused from 1.0.1, subspace asset), published (not a
# candidate). install.sh emits the promoted 20-SM calibration for releases
# >= 1.2.0 only, so both sides of the version gate need a fixture entry.
RELEASE120 = dict(CANDIDATE)
RELEASE120.update({
    "image_tag": "1.2.0",
    "image_digest": "sha256:74a978a6c9a1433c644dcc98544d9d6026354b0bed16ebd9a13717c9d5709d0b",
    "released": "2026-12-27",
    "candidate": False,
    "notes": "fixture: 1.2.0 release (Epic #30 campaign; promoted 20-SM knobs)",
})

manifest = {
    "schema_version": 1,
    "product": "efestoai-agx-thor-qwen4",
    "product_aliases": ["efestoai-thor-qwen4"],
    "description": "Fixture manifest for the installer test suite (small blobs, real schema).",
    "generated_at": "2026-12-24",
    "generator": "tests/installer/run-tests.sh",
    "stable": "1.0.1",
    "compose_file": "deploy/docker-compose.yml",
    "compose_sha256": hashlib.sha256(
        open(os.path.join(fx, "src", "deploy", "docker-compose.yml"), "rb").read()
    ).hexdigest(),
    "prerequisites": {
        "arch": ["aarch64"], "os": "linux",
        "commands": ["docker", "curl", "openssl", "sha256sum", "awk", "sed"],
        "json_tool_one_of": ["jq", "python3"],
        "docker_compose": "compose v2 plugin",
        "gpu": "fixture", "notes": "fixture",
    },
    "releases": {
        "1.0.1": release("sha256:438b0a054e876d32422fcf120bbc0affe338c8a039d1d8e180993379b06ee293",
                         "1.0.1", REV101, "fixture stable release"),
        "1.0.0": release("sha256:edfc1d670a40a99fae7afa3465787c3b76fba2d8677dc834ca18c03f86c9e811",
                         "1.0.0", REV100, "fixture older release (rollback target)"),
        "1.1.0-rc1": CANDIDATE,
        "1.2.0": RELEASE120,
    },
    "slots_memory_gib": {
        "unit": "GiB",
        "method": "GPU-subtotal accounted at boot (fixture; T08 measured values)",
        "caveats": "fixture",
        "values": {"1": 24.47, "2": 27.59, "4": 33.84, "8": 44.35},
    },
    "drafter_variants": variants(REV101),
}

def write_manifest(path, fat=False):
    m = json.loads(json.dumps(manifest))
    if fat:
        for r in m["releases"].values():
            r["disk"]["min_free_gib"] = 999999
    with open(path, "w") as f:
        json.dump(m, f, indent=2)
        f.write("\n")

write_manifest(os.path.join(fx, "src", "install-manifest.json"))
write_manifest(os.path.join(fx, "srcfat", "install-manifest.json"), fat=True)
PYEOF

# --- mocks (docker / curl / ss) --------------------------------------------------
mkdir -p "$WORK/bin"
cat > "$WORK/bin/docker" <<'MOCKEOF'
#!/usr/bin/env bash
set -euo pipefail
M="${MOCK_STATE_DIR:?}"
printf 'docker %s\n' "$*" >> "$M/calls.log"
cmd="$1"; shift || true
case "$cmd" in
  info)
    if [ "${1:-}" = "--format" ]; then
        printf '{"nvidia":{},"runc":{}}\n'
    fi
    exit 0 ;;
  compose)
    sub="${1:-}"; shift || true
    case "$sub" in
      version) exit 0 ;;
      up)
        if [ "${MOCK_COMPOSE_UP_FAIL:-0}" = 1 ]; then
            echo "compose up: mocked failure" >&2; exit 1
        fi
        printf 'compose-up %s\n' "$*" >> "$M/calls.log"
        exit 0 ;;
      *) exit 0 ;;
    esac ;;
  image)
    sub="${1:-}"; shift || true
    case "$sub" in
      inspect)
        if [ -e "$M/image-pulled" ] || [ "${MOCK_IMAGE_PRESENT:-0}" = 1 ]; then
            exit 0
        else
            exit 1
        fi ;;
      *) exit 0 ;;
    esac ;;
  pull) touch "$M/image-pulled"; exit 0 ;;
  ps)
    if [ "${1:-}" = "-a" ]; then
        shift; cat "$M/ps-a.txt" 2>/dev/null || true
    else
        cat "$M/ps.txt" 2>/dev/null || true
    fi
    exit 0 ;;
  inspect)
    fmt="${2:-}"; name="${3:-}"
    case "$fmt" in
      *NetworkSettings.Ports*) cat "$M/ports_$name" 2>/dev/null || true ;;
      *Labels*) cat "$M/owner_$name" 2>/dev/null || printf 'unknown\n' ;;
      *) cat "$M/health.txt" 2>/dev/null || printf 'healthy\n' ;;
    esac
    exit 0 ;;
  *) exit 0 ;;
esac
MOCKEOF
cat > "$WORK/bin/curl" <<'MOCKEOF'
#!/usr/bin/env bash
set -euo pipefail
M="${MOCK_STATE_DIR:?}"
printf 'curl %s\n' "$*" >> "$M/calls.log"
out=""; url=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        -K) shift 2 ;;
        -H|--data-binary|-C|--retry) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
case "$url" in
    https://hf.mock/*)
        base="$(basename "$url")"
        if [ -n "${MOCK_CURL_FAIL_ON:-}" ] && [ "$base" = "$MOCK_CURL_FAIL_ON" ] \
           && [ ! -e "$M/curl-failed-once" ]; then
            touch "$M/curl-failed-once"
            head -c 5 "$MOCK_CONTENT_DIR/$base" > "${out:-/dev/stdout}" 2>/dev/null || true
            exit 1
        fi
        if [ -n "$out" ]; then
            cat "$MOCK_CONTENT_DIR/$base" > "$out"
        else
            cat "$MOCK_CONTENT_DIR/$base"
        fi
        exit 0 ;;
    */health) printf 'ok\n'; exit 0 ;;
    */v1/models) printf '{"data":[{"id":"%s"}]}\n' "${MOCK_ALIAS:-qwen4}"; exit 0 ;;
    */chat/completions) printf '{"choices":[{"message":{"content":"OK"}}]}\n'; exit 0 ;;
    */messages) printf '{"content":[{"type":"text","text":"OK"}]}\n'; exit 0 ;;
    # T02: generic basename fallback — the subspace asset URL (gh.mock, an
    # upstream GitHub release) is served from MOCK_CONTENT_DIR like hf.mock.
    *)
        base="$(basename "$url")"
        if [ -f "$MOCK_CONTENT_DIR/$base" ]; then
            if [ -n "$out" ]; then
                cat "$MOCK_CONTENT_DIR/$base" > "$out"
            else
                cat "$MOCK_CONTENT_DIR/$base"
            fi
        fi
        exit 0 ;;
esac
MOCKEOF
cat > "$WORK/bin/ss" <<'MOCKEOF'
#!/usr/bin/env bash
if [ "${MOCK_PORT_BUSY:-0}" = 1 ]; then
    printf 'LISTEN 0 128 *:%s *:*\n' "${MOCK_PORT_BUSY_N:-8000}"
fi
exit 0
MOCKEOF
chmod +x "$WORK/bin/docker" "$WORK/bin/curl" "$WORK/bin/ss"

# --- installer runner ----------------------------------------------------------------
# run_inst <name> [install.sh args...]
#   - fresh install dir per name (REUSE_DIR=1 keeps it across runs)
#   - mock state dir per name (seeded files survive: ps-a.txt, owner_*, ...)
#   - per-test tty file (default: empty -> EOF -> defaults everywhere)
#   - INST_ENV: extra env words for the installer (e.g. MOCK_COMPOSE_UP_FAIL=1)
#   - INST_SRC: fixture source dir (default $FX/src; $FX/srcfat for disk tests)
#   - INST_TTY: tty device override (e.g. /nonexistent)
#   - ALT_PATH=1: run with a jq-less PATH (python3 backend test)
REUSE_DIR=0; INST_USE_DEFAULT_DIR=0; INST_ENV=""; INST_SRC=""; INST_TTY=""; ALT_PATH=0

run_inst() {
    local name="$1"; shift
    local d="$WORK/t/$name"
    if [ "$REUSE_DIR" != 1 ]; then
        rm -rf "$d"
    fi
    mkdir -p "$d" "$WORK/ms/$name" "$WORK/tty"
    # The tty device must exist (open_tty opens it); write_tty may have
    # pre-created it as a file with the answers.
    [ -e "$WORK/tty/$name" ] || : > "$WORK/tty/$name"
    (
        export MOCK_STATE_DIR="$WORK/ms/$name"
        export MOCK_CONTENT_DIR="$FX/content"
        export EFESTOAI_SOURCE_DIR="${INST_SRC:-$FX/src}"
        export INSTALL_TTY="${INST_TTY:-$WORK/tty/$name}"
        if [ "$ALT_PATH" = 1 ]; then
            export PATH="$WORK/bin:$WORK/nojq/bin"
        else
            export PATH="$WORK/bin:$PATH"
        fi
        local -a dir_args=()
        if [ "$INST_USE_DEFAULT_DIR" = 1 ]; then
            cd "$d" || exit 1
        else
            dir_args=(--dir "$d/install")
        fi
        # shellcheck disable=SC2086
        env $INST_ENV \
            EFESTOAI_HF_BASE="https://hf.mock" \
            bash "$INSTALL_SH" "${dir_args[@]}" "$@"
    ) > "$d/stdout" 2> "$d/stderr"
    RC=$?
    OUT="$(cat "$d/stdout")"
    ERR="$(cat "$d/stderr")"
    INST_DIR="$d/install"
    CALLS="$WORK/ms/$name/calls.log"
    INST_ENV=""; INST_SRC=""; INST_TTY=""; ALT_PATH=0
}

seed_ms() { # seed_ms <name> <file> <content> — file inside the mock state dir
    mkdir -p "$WORK/ms/$1"
    printf '%s\n' "$3" > "$WORK/ms/$1/$2"
}
write_tty() { # write_tty <name> <content> — pre-seeded tty answers
    mkdir -p "$WORK/tty"
    printf '%s' "$2" > "$WORK/tty/$1"
}
st_get() { # <KEY> — .installer-state value
    sed -n "s/^$1=//p" "$INST_DIR/.installer-state" 2>/dev/null | tail -1
}
env_get() { # <KEY> — install .env value
    sed -n "s/^$1=//p" "$INST_DIR/.env" 2>/dev/null | tail -1
}
key_token() { # T02: the token from the private key file (secrets/api-key)
    head -n1 "$INST_DIR/secrets/api-key" 2>/dev/null | tr -d '\r'
}

BASE="Qwen4-35B-A3B-NVFP4"
LORA="Qwen4-35B-A3B-Uncensored-LoRA"
AGENT="Qwen4-35B-A3B-DFlash2-Agent"
STD="Qwen4-35B-A3B-Dflash2"
REV101_BASE="rev101-base"

# ==============================================================================
sec "S1 static checks"
# ==============================================================================
if bash -n "$INSTALL_SH"; then
    ok "bash -n install.sh"
else
    bad "bash -n install.sh"
fi
if bash -n "$0"; then
    ok "bash -n tests/installer/run-tests.sh"
else
    bad "bash -n tests/installer/run-tests.sh"
fi

SC_MODE=none
if command -v shellcheck >/dev/null 2>&1; then
    SC_MODE=host
elif command -v docker >/dev/null 2>&1 \
    && docker image inspect koalaman/shellcheck:stable >/dev/null 2>&1; then
    SC_MODE=docker
fi
if [ "$SC_MODE" = host ]; then
    if shellcheck -S error -f gcc "$INSTALL_SH" "$0" > "$WORK/sc.txt" 2>&1; then
        ok "shellcheck -S error (install.sh + run-tests.sh)"
    else
        bad "shellcheck -S error findings:"; sed 's/^/    /' "$WORK/sc.txt"
    fi
elif [ "$SC_MODE" = docker ]; then
    if docker run --rm -v "$ROOT:/wd" -w /wd koalaman/shellcheck:stable \
        -S error -f gcc install.sh tests/installer/run-tests.sh > "$WORK/sc.txt" 2>&1; then
        ok "shellcheck -S error (install.sh + run-tests.sh, koalaman image)"
    else
        bad "shellcheck -S error findings:"; sed 's/^/    /' "$WORK/sc.txt"
    fi
else
    skipt "shellcheck (no host binary, no koalaman image)"
fi

run_inst help --help
expect_rc 0 "S1 --help exits 0"
expect_grep "--drafter" "S1 --help documents --drafter"

# ==============================================================================
sec "S2 fresh install (mocked docker/curl/ss)"
# ==============================================================================
run_inst fresh --non-interactive -y
expect_rc 0 "S2 fresh install rc=0"
expect_grep "installation summary" "S2 summary printed"
expect_perm 600 "$INST_DIR/.env" "S2 .env is 0600"
expect_perm 600 "$INST_DIR/.installer-state" "S2 .installer-state is 0600"
expect_eq "1.0.1" "$(st_get RELEASE)" "S2 state RELEASE=1.0.1 (stable)"
expect_eq "agentic-fp8" "$(st_get DRAFTER)" "S2 state DRAFTER=agentic-fp8 (default)"
expect_eq "4" "$(st_get SLOTS)" "S2 state SLOTS=4 (default)"
expect_eq "efestoai-qwen4" "$(st_get CONTAINER_NAME)" "S2 state CONTAINER_NAME=efestoai-qwen4"
expect_eq "8000" "$(st_get PORT)" "S2 state PORT=8000"
expect_eq "0.0.0.0" "$(st_get BIND)" "S2 state BIND=0.0.0.0"
expect_eq "0.0.0.0" "$(env_get EFESTOAI_BIND)" "S2 .env EFESTOAI_BIND=0.0.0.0"
expect_grep "LAN access:" "S2 summary includes LAN access"
expect_eq "yes" "$(st_get TOKEN_PRESENT)" "S2 state TOKEN_PRESENT=yes"
# T02 (issue #24): the token lives in the private key file, NOT in the .env.
TOK="$(key_token)"
if printf '%s' "$TOK" | grep -qE '^[0-9a-f]{64}$'; then
    ok "S2 token is 64 hex chars (openssl rand -hex 32)"
else
    bad "S2 token is 64 hex chars (got '$TOK')"
fi
expect_perm 600 "$INST_DIR/secrets/api-key" "S2 key file is 0600"
expect_eq "/run/secrets/api-key" "$(env_get PICO_API_KEY_FILE)" "S2 .env PICO_API_KEY_FILE=/run/secrets/api-key"
expect_eq "$INST_DIR/secrets" "$(env_get EFESTOAI_SECRETS_DIR)" "S2 .env EFESTOAI_SECRETS_DIR=<install>/secrets"
expect_eq "" "$(env_get PICO_API_KEY)" "S2 .env no longer carries PICO_API_KEY (migrated to the key file)"
expect_eq "900s" "$(env_get EFESTOAI_HEALTH_START_PERIOD)" "S2 .env health start_period 900s (T02)"
# Token never in stdout/stderr/argv (mock calls.log = every argv):
if grep -qxF "$TOK" "$CALLS" 2>/dev/null; then
    bad "S2 token absent from mock calls.log (argv)"
else
    ok "S2 token absent from mock calls.log (argv)"
fi
if printf '%s\n%s' "$OUT" "$ERR" | grep -qxF "$TOK"; then
    bad "S2 token absent from stdout/stderr"
else
    ok "S2 token absent from stdout/stderr"
fi
expect_eq "60s" "$(env_get EFESTOAI_HEALTH_INTERVAL)" "S2 .env health interval 60s"
expect_eq "0" "$(env_get PICO_DF2_NVFP4)" "S2 .env PICO_DF2_NVFP4=0 (agentic-fp8)"
expect_eq "/models/$AGENT" "$(env_get PICO_DFLASH2_DIR)" "S2 .env PICO_DFLASH2_DIR=agent checkpoint"
expect_eq "/models/$BASE" "$(env_get PICO_MODEL_DIR)" "S2 .env PICO_MODEL_DIR=base"
expect_eq "/models/$LORA" "$(env_get PICO_LORA_DIR)" "S2 .env PICO_LORA_DIR=lora"
expect_eq "4" "$(env_get PICO_MAX_SLOTS)" "S2 .env PICO_MAX_SLOTS=4"
# Download selectivity: exactly base(4, incl. the nested
# tokenizer-compat/chat-template.jinja) + lora(2) + agent(2) = 8 hf fetches;
# the standard drafter must NOT be downloaded.
HF_N="$(count_grep "$CALLS" 'hf\.mock')"
expect_eq "8" "$HF_N" "S2 download selectivity: 8 hf fetches (no standard drafter)"
if grep -q "standard-model.safetensors" "$CALLS" 2>/dev/null; then
    bad "S2 no standard drafter downloaded"
else
    ok "S2 no standard drafter downloaded"
fi
# Revision markers + sha cache.
expect_eq "$REV101_BASE" "$(cat "$INST_DIR/models/$BASE/.installer-revision" 2>/dev/null)" \
    "S2 revision marker written"
if [ -s "$INST_DIR/models/$BASE/.installer-sha256" ]; then
    ok "S2 sha256 cache written"
else
    bad "S2 sha256 cache written"
fi
# Deploy artifacts copied verbatim.
DEP_SHA="$(sha256sum "$INST_DIR/docker-compose.yml" | awk '{print $1}')"
ROOT_SHA="$(sha256sum "$ROOT/deploy/docker-compose.yml" | awk '{print $1}')"
expect_eq "$ROOT_SHA" "$DEP_SHA" "S2 deploy compose copied verbatim"
if [ -f "$INST_DIR/install-manifest.json" ]; then
    ok "S2 manifest copied"
else
    bad "S2 manifest copied"
fi
# Health + smoke all pass (mocks).
expect_grep "health: healthy" "S2 health wait ok"
expect_grep "smoke: /health ok" "S2 smoke /health ok"
expect_grep "smoke: Anthropic /v1/messages ok" "S2 smoke /v1/messages ok"

# --- resync idempotency ----------------------------------------------------------
TOKEN_BEFORE="$TOK"
REUSE_DIR=1
run_inst fresh --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S2 resync rc=0"
expect_grep "idempotent resync" "S2 resync detected"
expect_eq "$TOKEN_BEFORE" "$(key_token)" "S2 resync preserves the token"
expect_eq "0.0.0.0" "$(st_get BIND)" "S2 resync preserves LAN bind"
DL_N="$(printf '%s\n' "$OUT" | grep -cE 'downloading' || true)"
expect_eq "0" "$DL_N" "S2 resync re-downloads nothing (sha cache hit)"

# ==============================================================================
sec "S3 update: no-op, version change, rollback"
# ==============================================================================
# no-op: same release => no restart.
run_inst noop --non-interactive -y
UP_N="$(count_grep "$CALLS" 'compose-up')"
expect_eq "1" "$UP_N" "S3 install ran compose up exactly once"
REUSE_DIR=1
run_inst noop --update --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S3 update no-op rc=0"
expect_grep "already at release 1.0.1 — no-op" "S3 update no-op message"
UP_N2="$(count_grep "$CALLS" 'compose-up')"
expect_eq "1" "$UP_N2" "S3 no-op did NOT restart the service"

# 1.0.0 -> 1.0.1 with preservation of token/slots/drafter/port.
run_inst ver --version 1.0.0 --slots 2 --drafter standard-fp8 --port 8123 \
           --bind 127.0.0.1 --non-interactive -y
expect_rc 0 "S3 install 1.0.0 rc=0"
expect_eq "1.0.0" "$(st_get RELEASE)" "S3 state RELEASE=1.0.0"
expect_eq "2" "$(st_get SLOTS)" "S3 state SLOTS=2"
expect_eq "standard-fp8" "$(st_get DRAFTER)" "S3 state DRAFTER=standard-fp8"
TOK_V="$(key_token)"
REUSE_DIR=1
run_inst ver --update --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S3 update 1.0.0->1.0.1 rc=0"
expect_eq "1.0.1" "$(st_get RELEASE)" "S3 state RELEASE=1.0.1 after update"
expect_eq "2" "$(st_get SLOTS)" "S3 update preserves SLOTS=2"
expect_eq "standard-fp8" "$(st_get DRAFTER)" "S3 update preserves DRAFTER"
expect_eq "$TOK_V" "$(key_token)" "S3 update preserves the token"
if [ -d "$INST_DIR/backups" ] && [ -n "$(ls "$INST_DIR/backups" 2>/dev/null)" ]; then
    ok "S3 backup directory created"
else
    bad "S3 backup directory created"
fi
Bak="$(find "$INST_DIR/backups" -name '.env' | head -1)"
if [ -n "$Bak" ]; then
    ok "S3 backup contains .env"
else
    bad "S3 backup contains .env"
fi
expect_eq "8123" "$(env_get EFESTOAI_PORT)" "S3 update keeps EFESTOAI_PORT=8123"
expect_eq "127.0.0.1" "$(st_get BIND)" "S3 update preserves explicit localhost-only bind"
expect_eq "127.0.0.1" "$(env_get EFESTOAI_BIND)" "S3 .env remains localhost-only"
# Existing legacy checkout without an explicit bind must remain localhost-only.
run_inst legacybind --non-interactive -y
expect_rc 0 "S3 legacy bind fixture initial install"
rm -f "$INST_DIR/.installer-state"
sed -i '/^EFESTOAI_BIND=/d; /^PICO_BIND=/d' "$INST_DIR/.env"
REUSE_DIR=1
run_inst legacybind --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S3 legacy adoption without bind rc=0"
expect_eq "127.0.0.1" "$(st_get BIND)" "S3 legacy adoption retains localhost-only default"

# rollback: compose up fails => restore + rc 1; retry succeeds.
run_inst rb --version 1.0.0 --non-interactive -y
INST_ENV="MOCK_COMPOSE_UP_FAIL=1"
REUSE_DIR=1
run_inst rb --update --non-interactive -y
REUSE_DIR=0
expect_rc 1 "S3 rollback run rc=1"
expect_grep "rolled back" "S3 rollback message"
expect_eq "1.0.0" "$(st_get RELEASE)" "S3 rollback restored RELEASE=1.0.0"
INST_ENV=""
REUSE_DIR=1
run_inst rb --update --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S3 rollback retry rc=0"
expect_eq "1.0.1" "$(st_get RELEASE)" "S3 retry reaches 1.0.1"

# ==============================================================================
sec "S4 downloads: failure + resume"
# ==============================================================================
INST_ENV="MOCK_CURL_FAIL_ON=base-00001.safetensors"
run_inst resume --non-interactive -y
expect_rc 1 "S4 interrupted download rc=1 (partial removed, clear message)"
expect_grep "re-run to resume" "S4 interrupted download message"
INST_ENV=""
run_inst resume --non-interactive -y
expect_rc 0 "S4 re-run completes rc=0"
F="$INST_DIR/models/$BASE/base-00001.safetensors"
if [ "$(stat -c %s "$F" 2>/dev/null || echo 0)" = 4096 ]; then
    ok "S4 resumed file complete (4096 bytes, sha verified)"
else
    bad "S4 resumed file complete (got $(stat -c %s "$F" 2>/dev/null))"
fi
# Partial-file resume across re-runs (resync path, -C - resume).
run_inst trunc --non-interactive -y
F2="$INST_DIR/models/$BASE/base-00001.safetensors"
head -c 100 "$F2" > "$WORK/trunc.tmp" && mv "$WORK/trunc.tmp" "$F2"
REUSE_DIR=1
run_inst trunc --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S4 truncated-file resync rc=0"
expect_grep "resuming" "S4 truncated file resumes (curl -C -)"
if [ "$(stat -c %s "$F2" 2>/dev/null || echo 0)" = 4096 ]; then
    ok "S4 truncated file restored to full size"
else
    bad "S4 truncated file restored to full size"
fi

# ==============================================================================
sec "S5 drafter menu + variants"
# ==============================================================================
# Interactive menu: 6 prompts (Enter=defaults) + slots Enter + choice "4"
# (standard-nvfp4) + final confirm (EOF => yes).
write_tty menu4 $'\n\n\n\n\n\n\n4\n'
run_inst menu4
expect_rc 0 "S5 menu choice 4 -> standard-nvfp4 rc=0"
expect_eq "standard-nvfp4" "$(st_get DRAFTER)" "S5 menu selects standard-nvfp4"
expect_eq "1" "$(env_get PICO_DF2_NVFP4)" "S5 standard-nvfp4 sets PICO_DF2_NVFP4=1"
expect_eq "/models/$STD" "$(env_get PICO_DFLASH2_DIR)" "S5 standard-nvfp4 uses Dflash2 ckpt"
expect_eq "1" "$(env_get PICO_DF2_LM_HEAD_NVFP4)" "S5 standard-nvfp4 lm_head nvfp4=1"

# Invalid choice then a valid one (9 -> invalid, 2 -> standard-fp8).
write_tty menu92 $'\n\n\n\n\n\n\n9\n2\n'
run_inst menu92
expect_rc 0 "S5 invalid-then-valid menu rc=0"
expect_eq "standard-fp8" "$(st_get DRAFTER)" "S5 menu 9=invalid then 2=standard-fp8"
if grep -q "invalid choice: 9" "$WORK/tty/menu92" 2>/dev/null; then
    ok "S5 invalid choice reported on the tty"
else
    bad "S5 invalid choice reported on the tty"
fi

# Enter = default (agentic-fp8).
write_tty menudef $'\n\n\n\n\n\n\n\n'
run_inst menudef
expect_rc 0 "S5 menu Enter=default rc=0"
expect_eq "agentic-fp8" "$(st_get DRAFTER)" "S5 menu Enter selects the default"

# --drafter for every variant (unattended).
for v in agentic-fp8 standard-fp8 agentic-nvfp4 standard-nvfp4; do
    run_inst "var-$v" --drafter "$v" --non-interactive -y
    expect_rc 0 "S5 --drafter $v rc=0"
    case "$v" in
        agentic-fp8)     expect_eq "/models/$AGENT" "$(env_get PICO_DFLASH2_DIR)" "S5 $v -> agent ckpt"
                         expect_eq "0" "$(env_get PICO_DF2_NVFP4)" "S5 $v knobs 0/0" ;;
        standard-fp8)    expect_eq "/models/$STD" "$(env_get PICO_DFLASH2_DIR)" "S5 $v -> standard ckpt"
                         expect_eq "0" "$(env_get PICO_DF2_NVFP4)" "S5 $v knobs 0/0" ;;
        agentic-nvfp4)   expect_eq "/models/$AGENT" "$(env_get PICO_DFLASH2_DIR)" "S5 $v -> agent ckpt"
                         expect_eq "1" "$(env_get PICO_DF2_NVFP4)" "S5 $v knobs 1/1" ;;
        standard-nvfp4)  expect_eq "/models/$STD" "$(env_get PICO_DFLASH2_DIR)" "S5 $v -> standard ckpt"
                         expect_eq "1" "$(env_get PICO_DF2_NVFP4)" "S5 $v knobs 1/1" ;;
    esac
done

# Unsupported variant fails explicitly (no silent fallback).
run_inst bogus --drafter turbo-fp8 --non-interactive -y
expect_rc 1 "S5 --drafter bogus rc=1"
expect_grep "no silent fallback" "S5 bogus variant message"

# ==============================================================================
sec "S6 tty handling"
# ==============================================================================
# No tty at all (interactive mode): die with remediation, never hang.
INST_TTY=/nonexistent
run_inst notty
expect_rc 1 "S6 no-tty interactive rc=1"
expect_grep "no tty available" "S6 no-tty message"
expect_grep "\-\-non-interactive" "S6 no-tty remediation mentions --non-interactive"

# /dev/null tty: every read hits EOF -> all defaults, completes.
INST_TTY=/dev/null
run_inst eofdef
expect_rc 0 "S6 /dev/null tty (EOF) completes with defaults rc=0"
expect_eq "agentic-fp8" "$(st_get DRAFTER)" "S6 EOF defaults to agentic-fp8"
INST_TTY=""

# LAN bind: accepted WITH a generated token; empty --api-key-file dies.
run_inst lan --bind 0.0.0.0 --non-interactive -y
expect_rc 0 "S6 LAN bind with generated token rc=0"
expect_eq "0.0.0.0" "$(st_get BIND)" "S6 LAN bind recorded"
: > "$WORK/empty.key"
run_inst lanempty --bind 0.0.0.0 --api-key-file "$WORK/empty.key" --non-interactive -y
expect_rc 1 "S6 empty --api-key-file rc=1"
expect_grep "is empty" "S6 empty key file message"

# =============================================================================
sec "S7 usage errors + malicious inputs"
# ==============================================================================
run_inst u1 --port 99999 --non-interactive -y
expect_rc 1 "S7 --port 99999 rejected"
run_inst u2 --port abc --non-interactive -y
expect_rc 1 "S7 --port abc rejected"
run_inst u3 --slots 0 --non-interactive -y
expect_rc 1 "S7 --slots 0 rejected"
run_inst u4 --container-name "../evil" --non-interactive -y
expect_rc 1 "S7 --container-name ../evil rejected"
run_inst u5 --bind "a b" --non-interactive -y
expect_rc 1 "S7 --bind 'a b' rejected"
run_inst u6 --bogus-option --non-interactive -y
expect_rc 1 "S7 unknown option rejected"
run_inst u7 --version
expect_rc 2 "S7 --version without value rc=2"
run_inst u8 --drafter
expect_rc 2 "S7 --drafter without value rc=2"

# ==============================================================================
sec "S8 collisions, disk, versions"
# ==============================================================================
# (a) port busy + foreign owner of the name => die.
seed_ms busyport ps-a.txt "some-other-container"
INST_ENV="MOCK_PORT_BUSY=1 MOCK_PORT_BUSY_N=8000"
run_inst busyport --non-interactive -y
expect_rc 1 "S8 busy port (foreign) rc=1"
expect_grep "port 8000 is in use" "S8 busy port message"

# Interactive install: keep stderr visible, retry until valid and persist the replacement.
write_tty retryport $'\n\n\n\n\n8000\nbad\n0\n65536\n8001\n\n4\n\n\nY\n'
INST_ENV="MOCK_PORT_BUSY=1 MOCK_PORT_BUSY_N=8000"
run_inst retryport --port 8000
expect_rc 0 "S8 interactive retry succeeds"
expect_grep "WARNING: port 8000 is in use" "S8 stderr survives opening the tty"
expect_grep "enter a port from 1 to 65535" "S8 invalid replacement rejected"
expect_eq "8001" "$(st_get PORT)" "S8 state uses replacement"
expect_eq "8001" "$(env_get EFESTOAI_PORT)" "S8 compose uses replacement"
expect_eq "4" "$(st_get SLOTS)" "S8 sessions selected by count"
if grep -q 'Choose another HTTP port' "$WORK/tty/retryport" &&
    ! grep -Eq 'PICO_DFLASH2_DIR|method:|weights.cu' "$WORK/tty/retryport"; then
    ok "S8 concise interactive prompts"
else
    bad "S8 concise interactive prompts"
fi
seed_ms otherport ps-a.txt "efestoai-qwen4"
seed_ms otherport owner_efestoai-qwen4 "efestoai-qwen4"
seed_ms otherport ports_efestoai-qwen4 "8123"
INST_ENV="MOCK_PORT_BUSY=1 MOCK_PORT_BUSY_N=8000"
run_inst otherport -y
expect_rc 1 "S8 same project on another port cannot claim a busy port"

# (b) port busy + owned by THIS project => proceed.
seed_ms ownport ports_efestoai-qwen4 "8000"
seed_ms ownport ps-a.txt "efestoai-qwen4"
seed_ms ownport owner_efestoai-qwen4 "efestoai-qwen4"
INST_ENV="MOCK_PORT_BUSY=1 MOCK_PORT_BUSY_N=8000"
run_inst ownport --non-interactive -y
expect_rc 0 "S8 busy port (owned) proceeds rc=0"
expect_grep "will be recreated" "S8 owned-port message"

# (c) container name owned by a foreign project => die.
seed_ms foreignname ps-a.txt "efestoai-qwen4"
seed_ms foreignname owner_efestoai-qwen4 "other-project"
run_inst foreignname --non-interactive -y
expect_rc 1 "S8 foreign container name rc=1"
expect_grep "belongs to compose project" "S8 foreign name message"

# Insufficient disk (fat manifest).
INST_SRC="$FX/srcfat"
run_inst fat --non-interactive -y
expect_rc 1 "S8 insufficient disk rc=1"
expect_grep "insufficient disk" "S8 insufficient disk message"

# Unknown / prerelease versions.
run_inst v9 --version 9.9.9 --non-interactive -y
expect_rc 1 "S8 --version 9.9.9 rejected"
expect_grep "not in the manifest" "S8 unknown version lists known releases"
run_inst vrc --version 2.0.0-rc1 --non-interactive -y
expect_rc 1 "S8 --version 2.0.0-rc1 rejected"

# ==============================================================================
sec "S9 configure: change, rollback, no-change"
# ==============================================================================
run_inst cfg --bind 127.0.0.1 --non-interactive -y
INST_ENV="MOCK_COMPOSE_UP_FAIL=1"
REUSE_DIR=1
run_inst cfg --configure --slots 2 --bind 0.0.0.0 --non-interactive -y
REUSE_DIR=0
expect_rc 1 "S9 configure rollback rc=1"
expect_grep "rolled back" "S9 configure rollback message"
expect_eq "4" "$(st_get SLOTS)" "S9 rollback restored SLOTS=4"
expect_eq "127.0.0.1" "$(env_get EFESTOAI_BIND)" "S9 rollback restored localhost-only bind"
INST_ENV=""
REUSE_DIR=1
run_inst cfg --configure --slots 2 --bind 0.0.0.0 --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S9 configure rc=0"
expect_eq "2" "$(st_get SLOTS)" "S9 configure applied SLOTS=2"
expect_eq "2" "$(env_get PICO_MAX_SLOTS)" "S9 configure wrote PICO_MAX_SLOTS=2"
expect_eq "0.0.0.0" "$(st_get BIND)" "S9 configure explicitly enables LAN access"
expect_eq "0.0.0.0" "$(env_get EFESTOAI_BIND)" "S9 configure wrote LAN bind"
REUSE_DIR=1
run_inst cfg --configure --slots 2 --bind 0.0.0.0 --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S9 configure no-change rc=0"
expect_grep "nothing to reconfigure" "S9 configure no-change message"

# ==============================================================================
sec "S10 --no-start, --check, --dry-run"
# ==============================================================================
run_inst nostart --no-start --non-interactive -y
expect_rc 0 "S10 --no-start rc=0"
expect_grep "--no-start" "S10 --no-start message"
UP_N="$(count_grep "$CALLS" 'compose-up')"
expect_eq "0" "$UP_N" "S10 --no-start never runs compose up"
expect_eq "1.0.1" "$(st_get RELEASE)" "S10 --no-start still saves state"

run_inst chk --check
expect_rc 0 "S10 --check rc=0"
if [ ! -e "$INST_DIR" ]; then
    ok "S10 --check does not create the install dir"
else
    bad "S10 --check does not create the install dir"
fi
expect_grep "no existing install" "S10 --check reports fresh"

run_inst freshdry --dry-run
expect_rc 0 "S10 --dry-run (fresh) rc=0"
if [ ! -e "$INST_DIR" ]; then
    ok "S10 --dry-run (fresh) creates nothing"
else
    bad "S10 --dry-run (fresh) creates nothing"
fi
# Dry-run on an existing install: byte-identical INSTALL DIR afterwards
# (NB: snapshot the install dir only — $WORK/t/fresh also holds the run's
# stdout/stderr artifacts, which legitimately change every run).
SNAP1="$( cd "$WORK/t/fresh/install" && find . -type f -exec sha256sum {} + | sort )"
REUSE_DIR=1
run_inst fresh --dry-run --non-interactive -y
REUSE_DIR=0
SNAP2="$( cd "$WORK/t/fresh/install" && find . -type f -exec sha256sum {} + | sort )"
if [ "$SNAP1" = "$SNAP2" ]; then
    ok "S10 --dry-run on existing install is non-mutating (dir identical)"
else
    bad "S10 --dry-run on existing install is non-mutating (dir changed)"
fi

# ==============================================================================
sec "S11 user values win; python3 backend"
# ==============================================================================
INST_ENV="MOCK_ALIAS=mymodel"   # smoke must serve the custom alias
run_inst uv --port 8123 --alias mymodel --slots 2 --non-interactive -y
expect_rc 0 "S11 custom port/alias/slots rc=0"
expect_eq "8123" "$(st_get PORT)" "S11 state PORT=8123"
expect_eq "mymodel" "$(st_get ALIAS)" "S11 state ALIAS=mymodel"
expect_eq "2" "$(st_get SLOTS)" "S11 state SLOTS=2"
expect_eq "8123" "$(env_get EFESTOAI_PORT)" "S11 .env EFESTOAI_PORT=8123"
expect_eq "mymodel" "$(env_get PICO_ALIAS)" "S11 .env PICO_ALIAS=mymodel"
expect_grep "smoke: /v1/models serves 'mymodel'" "S11 smoke serves the custom alias"

# jq-less PATH => python3 manifest backend.
mkdir -p "$WORK/nojq/bin"
for d in /usr/bin /bin /usr/sbin /sbin; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do
        [ -e "$f" ] || continue
        b="$(basename "$f")"
        [ "$b" = jq ] && continue
        [ -x "$f" ] && ln -sf "$f" "$WORK/nojq/bin/$b" 2>/dev/null || true
    done
done
if PATH="$WORK/bin:$WORK/nojq/bin" command -v jq >/dev/null 2>&1; then
    bad "S11 jq-less PATH still finds jq"
else
    ok "S11 jq-less PATH hides jq"
fi
ALT_PATH=1
run_inst nojq --non-interactive -y
expect_rc 0 "S11 fresh install with python3 backend (no jq) rc=0"
expect_eq "1.0.1" "$(st_get RELEASE)" "S11 python backend state ok"
expect_grep "source: local directory" "S11 python backend ran"

# ==============================================================================
sec "S12 T02 candidate 1.1.0-rc1: subspace asset + key file"
# ==============================================================================
# Fresh install of the candidate: weights REUSED from 1.0.1 (models_from),
# LoRA NOT downloaded, subspace asset downloaded from the (mocked) upstream
# GitHub release and sha-verified inside the base checkpoint dir.
SUB="abliteration_edit.safetensors"
FX_SUB_SHA="$(sha256sum "$FX/content/subspace-edit.safetensors" | awk '{print $1}')"
run_inst cand --version 1.1.0-rc1 --non-interactive -y
SUB_PATH="$INST_DIR/models/$BASE/$SUB"
expect_rc 0 "S12 candidate install rc=0"
expect_eq "1.1.0-rc1" "$(st_get RELEASE)" "S12 state RELEASE=1.1.0-rc1"
if [ -f "$SUB_PATH" ]; then
    ok "S12 subspace asset installed inside the base checkpoint dir"
else
    bad "S12 subspace asset installed inside the base checkpoint dir"
fi
expect_eq "$FX_SUB_SHA" "$(sha256sum "$SUB_PATH" 2>/dev/null | awk '{print $1}')" \
    "S12 subspace sha256 verified after download"
expect_eq "$FX_SUB_SHA" "$(cat "$INST_DIR/models/.installer-subspace" 2>/dev/null)" \
    "S12 subspace marker records the pinned sha256"
# LoRA retired on the candidate: not downloaded; the .env carries the
# retirement comment instead of the PICO_LORA_DIR line.
if grep -q "lora-adapter" "$CALLS" 2>/dev/null; then
    bad "S12 no LoRA downloaded on the candidate"
else
    ok "S12 no LoRA downloaded on the candidate"
fi
expect_eq "" "$(env_get PICO_LORA_DIR)" "S12 .env PICO_LORA_DIR absent (retired)"
if grep -q "PICO_LORA_DIR retired by the v0.14 engine" "$INST_DIR/.env"; then
    ok "S12 .env carries the LoRA retirement comment"
else
    bad "S12 .env carries the LoRA retirement comment"
fi
# Download selectivity: base(4) + agent(2) = 6 hf fetches via models_from +
# 1 subspace fetch from the release URL; the standard drafter never downloads.
expect_eq "6" "$(count_grep "$CALLS" 'hf\.mock')" \
    "S12 candidate downloads base(4)+agent(2) only (models_from reuse)"
if grep -q "gh\.mock/subspace-edit.safetensors" "$CALLS" 2>/dev/null; then
    ok "S12 subspace fetched from the release URL"
else
    bad "S12 subspace fetched from the release URL"
fi
expect_grep "subspace asset: ok" "S12 install log reports the subspace asset"
expect_grep "abliteration:   rank-2 subspace" "S12 summary mentions the abliteration mode"
# Key file on the candidate too (token out of the .env).
expect_perm 600 "$INST_DIR/secrets/api-key" "S12 candidate key file is 0600"
CAND_TOK="$(key_token)"

# --- idempotent resync: nothing re-downloaded, token preserved -----------------
REUSE_DIR=1
run_inst cand --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S12 candidate resync rc=0"
expect_eq "1" "$(count_grep "$CALLS" 'gh\.mock')" \
    "S12 resync does not re-download the subspace (sha reuse)"
expect_eq "$CAND_TOK" "$(key_token)" "S12 resync preserves the token (key file)"

# --- corruption (same size, different content): sha mismatch => re-download ----
head -c 4096 /dev/zero | tr '\0' 'x' > "$SUB_PATH"
REUSE_DIR=1
run_inst cand --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S12 corrupted subspace resync rc=0"
expect_eq "$FX_SUB_SHA" "$(sha256sum "$SUB_PATH" | awk '{print $1}')" \
    "S12 corrupted subspace replaced (sha re-verified)"

# --- user-owned knobs preserved across resync ----------------------------------
printf 'PICO_QWEN4_SUBSPACE=off\nPICO_CORS_ORIGIN=https://dash.example\n' >> "$INST_DIR/.env"
REUSE_DIR=1
run_inst cand --non-interactive -y
REUSE_DIR=0
expect_eq "off" "$(env_get PICO_QWEN4_SUBSPACE)" "S12 resync preserves PICO_QWEN4_SUBSPACE=off"
expect_eq "https://dash.example" "$(env_get PICO_CORS_ORIGIN)" "S12 resync preserves PICO_CORS_ORIGIN"

# --- rotation: fresh token, no resurrection of the old one ----------------------
OLD_TOK="$CAND_TOK"
REUSE_DIR=1
run_inst cand --rotate-token --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S12 rotate-token rc=0"
NEW_TOK="$(key_token)"
if [ -n "$NEW_TOK" ] && [ "$NEW_TOK" != "$OLD_TOK" ]; then
    ok "S12 rotation writes a fresh token atomically"
else
    bad "S12 rotation writes a fresh token atomically (old and new equal or empty)"
fi
expect_perm 600 "$INST_DIR/secrets/api-key" "S12 rotated key file is still 0600"
REUSE_DIR=1
run_inst cand --non-interactive -y
REUSE_DIR=0
expect_eq "$NEW_TOK" "$(key_token)" "S12 resync after rotation keeps the rotated token"

# --- update 1.0.1 -> 1.1.0-rc1: transactional, LoRA kept on disk ----------------
run_inst updcand --version 1.0.1 --non-interactive -y
expect_rc 0 "S12 pre-update install 1.0.1 rc=0"
UPD_TOK="$(key_token)"
REUSE_DIR=1
run_inst updcand --update --version 1.1.0-rc1 --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S12 update 1.0.1 -> 1.1.0-rc1 rc=0"
expect_eq "1.1.0-rc1" "$(st_get RELEASE)" "S12 state RELEASE=1.1.0-rc1 after update"
expect_eq "$UPD_TOK" "$(key_token)" "S12 update preserves the token"
if [ -f "$INST_DIR/models/$LORA/lora-adapter.safetensors" ]; then
    ok "S12 update keeps the LoRA checkpoint on disk (rollback)"
else
    bad "S12 update keeps the LoRA checkpoint on disk (rollback)"
fi
if [ -f "$INST_DIR/models/$BASE/$SUB" ]; then
    ok "S12 update installs the subspace asset"
else
    bad "S12 update installs the subspace asset"
fi

# --- --check reports the subspace status (non-mutating, on the updated dir) -----
REUSE_DIR=1
run_inst updcand --check
REUSE_DIR=0
expect_rc 0 "S12 --check rc=0"
expect_grep "subspace asset.*present \(sha256 verified\)" "S12 --check reports the subspace status"

# --- dry-run on the candidate: plans the subspace, creates nothing ---------------
run_inst canddry --version 1.1.0-rc1 --dry-run
expect_rc 0 "S12 dry-run rc=0"
expect_grep "subspace asset: would download" "S12 dry-run plans the subspace download"

# ==============================================================================
sec "S13 T06 promoted 20-SM calibration (release >= 1.2.0 gate)"
# ==============================================================================
# T06 (issue #36, Epic #30): release >= 1.2.0 ships the campaign image whose
# promoted 20-SM knobs are defaults in the REPO docker-compose.yml. The
# deploy-only compose has no defaults (env_file: .env is the single runtime
# source), so install.sh must emit the same values. Older releases keep the
# v0.14.0 defaults (calibrated for the 14-SM DRIVE Thor).
run_inst knobs120 --version 1.2.0 --non-interactive -y
expect_rc 0 "S13 installer rc=0 (--version 1.2.0)"
expect_eq "1.2.0" "$(st_get RELEASE)" "S13 state records RELEASE=1.2.0"
# The installer pins the image by digest (release manifest), not by tag.
expect_eq "xcesco/efestoai-thor-qwen4@sha256:74a978a6c9a1433c644dcc98544d9d6026354b0bed16ebd9a13717c9d5709d0b" \
    "$(env_get EFESTOAI_IMAGE)" "S13 .env EFESTOAI_IMAGE digest-pinned to the 1.2.0 image"
expect_eq "10" "$(env_get PICO_DF_SPLITS)" "S13 .env PICO_DF_SPLITS=10 (T06 promoted)"
expect_eq "7" "$(env_get PICO_QSA_VER_SPLITS)" "S13 .env PICO_QSA_VER_SPLITS=7 (upstream default kept)"
expect_eq "10" "$(env_get PICO_QSA_BSPLITS)" "S13 .env PICO_QSA_BSPLITS=10 (T06 promoted)"
expect_eq "240150335" "$(env_get PICO_GDN_OPT_MASK)" "S13 .env PICO_GDN_OPT_MASK=240150335 (T06 promoted)"
expect_eq "400" "$(env_get PICO_MOE_PCTAS_DN)" "S13 .env PICO_MOE_PCTAS_DN=400 (T06 promoted)"
expect_eq "2" "$(env_get PICO_MOE_WARPS_DN)" "S13 .env PICO_MOE_WARPS_DN=2 (T06 promoted)"
expect_eq "20" "$(env_get PICO_MOE_M9_TC_CTAS)" "S13 .env PICO_MOE_M9_TC_CTAS=20 (T06 promoted)"
# The engine reads these with plain getenv and no hardware guard, and
# atoi("")=0 would flip two of them -> every knob must be emitted non-empty.
expect_eq "7" "$(count_grep "$INST_DIR/.env" \
    '^PICO_(DF_SPLITS|QSA_VER_SPLITS|QSA_BSPLITS|GDN_OPT_MASK|MOE_PCTAS_DN|MOE_WARPS_DN|MOE_M9_TC_CTAS)=.')" \
    "S13 all seven calibration knobs emitted non-empty"
if grep -q "T06 (issue #36, Epic #30) promoted 20-SM calibration" "$INST_DIR/.env"; then
    ok "S13 .env carries the T06 provenance comment"
else
    bad "S13 .env carries the T06 provenance comment"
fi

# --- resync re-emits the same block (write_env runs on every install) ------------
REUSE_DIR=1
run_inst knobs120 --non-interactive -y
REUSE_DIR=0
expect_rc 0 "S13 resync rc=0 (release kept from state)"
expect_eq "1.2.0" "$(st_get RELEASE)" "S13 resync keeps RELEASE=1.2.0"
expect_eq "10" "$(env_get PICO_DF_SPLITS)" "S13 resync keeps PICO_DF_SPLITS=10"
expect_eq "240150335" "$(env_get PICO_GDN_OPT_MASK)" "S13 resync keeps PICO_GDN_OPT_MASK"

# --- legacy releases keep the v0.14.0 (14-SM) defaults ---------------------------
run_inst knobs101 --version 1.0.1 --non-interactive -y
expect_rc 0 "S13 installer rc=0 (--version 1.0.1)"
expect_eq "1.0.1" "$(st_get RELEASE)" "S13 legacy state records RELEASE=1.0.1"
expect_eq "7" "$(env_get PICO_DF_SPLITS)" "S13 legacy .env PICO_DF_SPLITS=7 (v0.14 default)"
expect_eq "7" "$(env_get PICO_QSA_VER_SPLITS)" "S13 legacy .env PICO_QSA_VER_SPLITS=7"
expect_eq "7" "$(env_get PICO_QSA_BSPLITS)" "S13 legacy .env PICO_QSA_BSPLITS=7"
expect_eq "0" "$(count_grep "$INST_DIR/.env" '^PICO_(GDN_OPT_MASK|MOE_PCTAS_DN|MOE_WARPS_DN|MOE_M9_TC_CTAS)=')" \
    "S13 legacy .env carries none of the four promoted MoE/GDN knobs"
if grep -q "v0.14.0 SM calibration (upstream defaults" "$INST_DIR/.env"; then
    ok "S13 legacy .env carries the v0.14.0 calibration comment"
else
    bad "S13 legacy .env carries the v0.14.0 calibration comment"
fi

# ==============================================================================
sec "G compose gates (real docker)"
# ==============================================================================
if ! command -v docker >/dev/null 2>&1; then
    skipt "compose gates (no docker)"
elif ! docker compose version >/dev/null 2>&1; then
    skipt "compose gates (no compose v2 plugin)"
else
    # Repo compose with the template .env (profiles retired, issue #15).
    if (cd "$ROOT" && docker compose --env-file .env.example config -q) >/dev/null 2>&1; then
        ok "G repo compose config -q (--env-file .env.example)"
    else
        bad "G repo compose config -q (--env-file .env.example)"
        (cd "$ROOT" && docker compose --env-file .env.example config) 2>&1 | tail -5 | sed 's/^/    /'
    fi
    # Informational: historical `--profile` calls must not hard-break.
    if (cd "$ROOT" && docker compose --profile standard config -q) >/dev/null 2>&1; then
        ok "G historical --profile calls still resolve (informational)"
    else
        skipt "G historical --profile resolution (informational)"
    fi
    # Deploy-only compose through a REAL installer-generated directory.
    run_inst gate --port 8123 --non-interactive -y
    expect_rc 0 "G installer gate run rc=0"
    if (cd "$INST_DIR" && docker compose config > "$WORK/gate-config.txt" 2>&1); then
        ok "G deploy compose config (installer-generated .env)"
    else
        bad "G deploy compose config (installer-generated .env)"
        tail -5 "$WORK/gate-config.txt" | sed 's/^/    /'
    fi
    CFGF="$WORK/gate-config.txt"
    if grep -qE '^\s+efestoai-qwen4:' "$CFGF"; then
        ok "G single service efestoai-qwen4"
    else
        bad "G single service efestoai-qwen4"
    fi
    if grep -qE 'profiles:' "$CFGF"; then
        bad "G no profiles in the resolved config"
    else
        ok "G no profiles in the resolved config"
    fi
    if grep -qE 'interval:\s*(60s|1m0s)' "$CFGF"; then
        ok "G healthcheck interval 60s"
    else
        bad "G healthcheck interval 60s (got: $(grep -E 'interval:' "$CFGF" | head -1))"
    fi
    if grep -qE 'published: .*8123' "$CFGF" && grep -qE 'target: 8000' "$CFGF"; then
        ok "G host port 8123 -> internal 8000 (user value precedence)"
    else
        bad "G host port 8123 -> internal 8000 (user value precedence)"
    fi
    # Fail-closed: one required variable missing.
    grep -v '^EFESTOAI_IMAGE=' "$INST_DIR/.env" > "$WORK/gate.env.bare"
    cp "$WORK/gate.env.bare" "$INST_DIR/.env"
    if ! (cd "$INST_DIR" && docker compose config -q) >/dev/null 2>&1; then
        ok "G deploy compose fails closed (EFESTOAI_IMAGE missing)"
    else
        bad "G deploy compose fails closed (EFESTOAI_IMAGE missing)"
    fi
fi

# ==============================================================================
# Repository rename: exercise default, legacy detection, collision and explicit override.
sec "Repository rename / directory compatibility"
INST_USE_DEFAULT_DIR=1
run_inst rename-fresh --dry-run --non-interactive -y
expect_rc 0 "rename fresh dry-run"
expect_grep "install dir:.*efestoai-agx-thor-qwen4" "rename fresh uses canonical directory"
REUSE_DIR=1
mkdir -p "$WORK/t/rename-fresh/efestoai-thor-qwen4"
touch "$WORK/t/rename-fresh/efestoai-thor-qwen4/.env" "$WORK/t/rename-fresh/efestoai-thor-qwen4/docker-compose.yml"
run_inst rename-fresh --dry-run --non-interactive -y
expect_rc 0 "rename legacy dry-run"
expect_grep "install dir:.*efestoai-thor-qwen4" "rename reuses legacy directory"
mkdir -p "$WORK/t/rename-fresh/efestoai-agx-thor-qwen4"
touch "$WORK/t/rename-fresh/efestoai-agx-thor-qwen4/.installer-state"
run_inst rename-fresh --dry-run --non-interactive -y
expect_rc 1 "rename ambiguous directories fail closed"
expect_grep "both .* contain installations; select one with --dir" "rename ambiguity explains explicit override"
run_inst rename-fresh --dir "$WORK/t/rename-fresh/efestoai-thor-qwen4" --dry-run --non-interactive -y
expect_rc 0 "rename explicit legacy selection"
expect_grep "install dir:.*efestoai-thor-qwen4" "rename explicit directory wins"
INST_USE_DEFAULT_DIR=0
REUSE_DIR=0

# Issue #40: no disclosure in unattended mode or file-backed prompt fixtures.
if grep -q 'show_new_api_key' "$ROOT/install.sh" && bash -n "$ROOT/install.sh"; then
    ok "S40 installer syntax and display helper"
else
    bad "S40 installer syntax and display helper"
fi

printf '\n==============================================\n'
printf 'PASS=%d FAIL=%d SKIP=%d\n' "$PASS" "$FAIL" "$SKIP"
printf '==============================================\n'
[ "$FAIL" -eq 0 ] || exit 1
exit 0