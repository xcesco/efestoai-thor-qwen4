# Jetson-specific patches

This directory contains minimal patches to the pinned Pico Thor submodule
(`upstream/pico-thor-qwen4`, v0.12.0). The Dockerfile applies them in
filename order during the builder stage, using `git apply` with
`patch -p1` as a fallback.

**Current status:** no patches are required for v0.12.0. This README ensures that the directory is present in the build context.
The Dockerfile copies it even when there are no patch files.

To introduce a Jetson-specific change, add a `.patch` file to this directory.
Keep the change minimal, write code identifiers and comments in English, and
validate the patched engine before promoting it.

See [AGENTS.md](../../AGENTS.md) for the project's operating rules and
[the T04 report](../../reports/consolidation-1.0.0/T04.md) for the historical
build-context issue.
