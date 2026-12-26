# EfestoAI Thor Qwen4 — 1.1.0-rc1 (release candidate)

**Engine:** Pico Thor v0.14.0 · **Image:** `efestoai-thor-qwen4:1.1.0-rc1`
(local, `sha256:e5b7ae62f7b0…`) · **Architecture:** `linux/arm64` ·
**Hardware:** NVIDIA Jetson AGX Thor T5000 · **Date:** 2026-12-26

## Highlights

- **Pico v0.14.0 engine** (from v0.12.0): +26.3% aggregate decode
  throughput vs the frozen 1.0.1 baseline on Odino (8-slot parity
  campaign, 3 replicates, median 52.3 → 66.1 tok/s); 14 of 18
  benchmark workloads faster (up to +113%), all but 2 within the
  pre-fixed 5% threshold, 0 critical functional regressions.
- **LoRA-free orthogonal subspace (rank 2)** abliteration: 416 KiB
  VRAM across 26 layers, auto-detected from the model directory;
  configurable via `PICO_QWEN4_SUBSPACE` / `PICO_SUBSPACE_ALPHA`
  (`off` disables; measured faster aggregate with `off`, higher
  drafter acceptance with `on` — see report §3.2).
- **API key file** (`PICO_API_KEY_FILE`, 0600, atomic write, hot
  reload ~250 ms with zero-restart key rotation); the token leaves
  the generated `.env` and the container environment.
- **Web console v0.14** (7 tabs, CSP/XFO hardened, key-rotation
  button) and **gateway security**: body-size limit (413), SSE lease
  (429), CORS, SSRF-safe image URLs — 89 + 45 + 29 checks passing.
- **OpenAI + Anthropic APIs** fully validated, including
  `/v1/responses`, tool calling, agentic multi-turn and multimodal
  (vision) workloads.
- **One-command installer/update** aligned: candidate release in
  `install-manifest.json`, atomic idempotent subspace asset fetch
  (sha256-verified every run), transactional `--update` with secrets
  backup/restore, user knobs preserved on `.env` rewrite.
- **Default 4 slots** (1/2/4/8 configurable), `start_period` 900 s
  for cold loads under GPU contention.

## Known limitations

- `PICO_MAX_SSE_CLIENTS` not wired in the rc1 engine (effective cap
  12 from the default struct; 13th concurrent stream gets 429).
- Prefix-cache reuse near the 262144 context cap: prompts above
  ~242k tokens reuse ~247808 tokens (1024-block aligned) vs ~254–258k
  on 1.0.1 → two long-context workloads regress (−30%/−49%); the
  nominal 256K workload is at parity. Engine-level, documented as
  accepted exceptions (report §3.1).
- Image is a dynamic-link, unpruned build (~530 MiB compressed vs
  ~366 MiB of 1.0.1); the C04 pruning decision is deferred to the
  final 1.1.0 release.

## Validation summary

| Suite | Result |
|---|---|
| Kernel (image 1.1.0-rc1) | 79 PASS / 0 FAIL |
| Host unit tests | 4/4 (loader, antiloop, spec-tree, security; 0 ASan/UBSan) |
| Installer suite | 194 PASS / 0 FAIL / 1 SKIP (shellcheck absent) |
| Console / key-file / security / guards | 89/0 · 21/0 · 45/0 · 29/0 |
| API E2E / agentic / multimodal | 8/0 · 4/0 · 3/3 |
| A/B campaign (parity 8-slot) | 33 measures, 0 failures, aggregate +26.3% |
| Heterogeneous 4-session probe (256K+128K+32K+8K) | 4/4 OK |
| `make test-ci` (merged tree) | 7 PASS / 0 FAIL |

Full report (Italian): `reports/pico-v0.14.0/T04.md`; evidence under
`benchmarks/results/20261226-t04-ab/` and
`benchmarks/results/20261226-t04-hetero/`.

## Rollback

- Stable remains `1.0.1` (`xcesco/efestoai-thor-qwen4:1.0.1`,
  `sha256:438b0a05…`); `:runtime` = 1.0.0 (`edfc1d67…`).
- Weights reused from the 1.0.1 pins (no re-download); LoRA checkpoint
  kept on disk for rollback; `models/` mounted read-only.

*Not pushed, not published, stable not promoted — pending explicit
authorization.*