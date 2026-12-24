# Jetson-specific patches

This directory contains minimal patches to the pinned Pico Thor submodule
(`upstream/pico-thor-qwen4`, v0.12.0). The Dockerfile applies them in
filename order during the builder stage, using `git apply` with
`patch -p1` as a fallback.

**Current status:** no patches are required for v0.12.0. This README keeps
the directory tracked, because the Dockerfile copies it into the build
context even when there are no patches.

To introduce a Jetson-specific change, add a `.patch` file to this directory.
Keep the change minimal, write code identifiers and comments in English, and
validate the patched engine before promoting it.

See [AGENTS.md](../../AGENTS.md) for the project's operating rules and
[the T04 report](../../reports/consolidation-1.0.0/T04.md) for the historical
build-context issue.
