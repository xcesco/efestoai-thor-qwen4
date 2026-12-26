# Jetson-specific patches

This directory contains minimal patches to the pinned Pico Thor submodule
(`upstream/pico-thor-qwen4`, v0.14.0). The Dockerfile applies them in
filename order during the builder stage, using `git apply` with
`patch -p1` as a fallback.

**Current status:** one patch for v0.14.0 — `efestoai-console.patch` (console
web assets: persistent UI key in localStorage, EfestoAI release shown in place
of the bare engine version, single-column Requests layout on phones). Applied
AFTER the compile/link layers in the Dockerfile so the object cache stays
valid; the same RUN injects the `<title>` and the `efestoai-release` meta from
the `IMAGE_VERSION` build arg.

To introduce a Jetson-specific change, add a `.patch` file to this directory.
Keep the change minimal, write code identifiers and comments in English, and
validate the patched engine before promoting it.

See [AGENTS.md](../../AGENTS.md) for the project's operating rules and
[the T04 report](../../reports/consolidation-1.0.0/T04.md) for the historical
build-context issue.
