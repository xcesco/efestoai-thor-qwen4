# patches/jetson-thor — Jetson-specific patches (quilt-style)

Minimal patches applied to the pinned upstream submodule
(`upstream/pico-thor-qwen4` @ v0.12.0) by the Dockerfile builder stage
(`git apply` with a `patch -p1` fallback; the loop skips an empty
directory).

**Current status: EMPTY.** No outstanding Jetson patch is needed against
the pinned upstream v0.12.0 — the directory is kept tracked (via this
file) because the Dockerfile does `COPY patches/jetson-thor
patches/jetson-thor`, which fails on a checkout where the directory is
missing (risk R-T04-1 in reports/consolidation-1.0.0/T04.md; it existed
only as an untracked empty directory in the main checkout, so `docker
build` from a worktree failed). T11 (issue #12) made the build
reproducible from any checkout.

When a new patch is needed: add `<name>.patch` here (application order =
glob order), keep it minimal, identifiers/comments in English (AGENTS.md
rule 7).