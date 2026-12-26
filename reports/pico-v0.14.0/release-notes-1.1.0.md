# EfestoAI Thor Qwen4 — 1.1.0 (final)

**Engine:** Pico Thor v0.14.0 · **Image:** `xcesco/efestoai-thor-qwen4:1.1.0`
· **Architecture:** `linux/arm64` · **Hardware:** NVIDIA Jetson AGX Thor
T5000 · **Date:** 2026-12-26

## Highlights

- **Pico v0.14.0 engine** (from v0.12.0): +26.3% aggregate decode
  throughput vs the frozen 1.0.1 baseline on Odino (8-slot parity
  campaign, 3 replicates, median 52.3 → 66.1 tok/s); 14 of 18
  benchmark workloads faster (up to +113%), 16 of 18 within the
  pre-fixed 5% threshold, 0 critical functional regressions.
- **LoRA-free orthogonal subspace (rank 2)** abliteration: 416 KiB
  VRAM across 26 layers, auto-detected from the model directory;
  configurable via `PICO_QWEN4_SUBSPACE` / `PICO_SUBSPACE_ALPHA`
  (`off` disables; measured faster aggregate with `off`, higher
  drafter acceptance with `on` — report §3.2).
- **C04 pruning layout**: static link + nvprune (cubin sm_110 /
  sm_110a) + strip. 366 MiB compressed / 0.58 GiB extracted — the
  same footprint as 1.0.1 (−30.9% / −57.7% vs the dynamic-link rc1).
  Performance-neutral by construction (experiment #14: ±4% on 6/7
  workloads, bit-exact parity, invariant load times).
- **API key file** (`PICO_API_KEY_FILE`, 0600, atomic write, hot
  reload ~250 ms with zero-restart key rotation); the token leaves
  the generated `.env` and the container environment.
- **Web console v0.14** (7 tabs, CSP/XFO hardened, key-rotation
  button) and **gateway security**: body-size limit (413), SSE lease
  (429), CORS, SSRF-safe image URLs — 89 + 45 + 29 checks passing.
- **OpenAI + Anthropic APIs** fully validated, including
  `/v1/responses`, tool calling, agentic multi-turn and multimodal
  (vision) workloads.
- **Web console fixes**: the UI API key persists in localStorage (it was
  sessionStorage-only: on phones the key was lost when the tab closed,
  causing 401s); the Hardware tab shows the EfestoAI release **1.1.0**
  (injected from the `IMAGE_VERSION` build arg) next to the engine
  version; the Requests pane stacks single-column on phones with an
  internal table scroll instead of overflowing panels, and no longer
  overlaps the side cards in the stacked regimes (≤1180 px wide or
  ≤739 px tall): `.rq-rec`/`.cx-hist` kept `flex-basis: 0` there and
  collapsed to zero height, spilling the table and the chart over the
  cards below — now `flex: none` in those regimes (verified headless
  at 500/900 px: grid rows size to content, zero overlap).
- **Phone-panel imperfection fixes** (user screenshots, 2026-12-26):
  the floating axis tick ("50") on an idle hero chart is gone — the
  tick is emitted only when the 60 s series has samples; a phone in a
  wide CSS viewport (Chrome "desktop site" or zoomed-out → >760 px)
  now gets the phone-friendly workspace too (≤1000 px: 2×2 KPI
  ribbon, 2-column GPU cells, Requests table capped at 340 px with
  the Endpoint column hidden instead of an uncapped desktop row);
  the Load/Temp gauge tracks use `surface-500` so they stay visible
  at 0% instead of disappearing into the card background. Rebuilt
  image digest `sha256:e2592c0813f6…` (BUILD_SHA `764df90`), engine
  gate 82/0, console suite 89/0/0, live-verified headless at 500 and
  900 px.
- **One-command installer/update** aligned: final release in
  `install-manifest.json` (now `stable`), atomic idempotent subspace
  asset fetch (sha256-verified every run), transactional `--update`
  with secrets backup/restore, user knobs preserved on `.env`
  rewrite.
- **1/2/4/8 configurable slots** (4-slot default profile),
  `start_period` 900 s for cold loads under GPU contention.

## Known limitations

- `PICO_MAX_SSE_CLIENTS` not wired in the v0.14 engine (effective cap
  12 from the default struct; 13th concurrent stream gets 429).
- Prefix-cache reuse near the 262144 context cap: prompts above
  ~242k tokens reuse ~247808 tokens (1024-block aligned) vs ~254–258k
  on 1.0.1 → two long-context workloads regress (−30%/−49%); the
  nominal 256K workload is at parity. Engine-level, documented as
  accepted exceptions (report §3.1).
- Lexical quality not re-measured (historical gap since v0.12);
  baseline drafter acceptance not comparable across engine versions.

## Validation summary

| Suite | Result |
|---|---|
| Kernel (image 1.1.0, C04 build, rebuilt image) | 79 PASS / 0 FAIL (+3 loader/antiloop/spec-tree = 82/0) |
| Live smoke (health, OpenAI 200, Anthropic 200, wrong-key 401) | OK |
| Host unit tests | 4/4 (loader, antiloop, spec-tree, security; 0 ASan/UBSan) |
| Installer suite | 194 PASS / 0 FAIL / 1 SKIP (shellcheck absent) |
| Console / key-file / security / guards | 89/0 · 21/0 · 45/0 · 29/0 |
| API E2E / agentic / multimodal | 8/0 · 4/0 · 3/3 |
| A/B campaign (parity 8-slot) | 33 measures, 0 failures, aggregate +26.3% |
| Heterogeneous 4-session probe (256K+128K+32K+8K) | 4/4 OK |
| `make test-ci` (merged tree) | 7 PASS / 0 FAIL |

Full report (Italian): `reports/pico-v0.14.0/T04.md` (§13 = C04
rebuild); evidence under `benchmarks/results/20261226-t04-ab/` and
`benchmarks/results/20261226-t04-hetero/`.

## Rollback

- Previous stable `1.0.1` (`xcesco/efestoai-thor-qwen4:1.0.1`,
  `sha256:438b0a05…`) kept running as the rollback image;
  `:runtime` = 1.0.0 (`edfc1d67…`).
- Weights reused from the 1.0.1 pins (no re-download); LoRA checkpoint
  kept on disk for rollback; `models/` mounted read-only.