#!/usr/bin/env bash
# Update upstream submodule, rebuild, and run regression tests.
# Policy: never auto-promote an unvalidated version. If regression tests fail,
# the previous validated state is kept (git checkout back) and the update is
# reported as failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PREV=$(git -C upstream/pico-thor-qwen4 rev-parse HEAD)
echo ">>> Previous upstream ref: $PREV"

read -r -p ">>> New upstream ref (tag/commit/branch) [$PREV]: " NEW_REF
NEW_REF="${NEW_REF:-$PREV}"

git -C upstream/pico-thor-qwen4 fetch --tags origin 2>&1 | tail -2
git -C upstream/pico-thor-qwen4 checkout "$NEW_REF" 2>&1 | tail -2

echo ">>> Rebuild..."
docker compose build 2>&1 | tail -5 || { echo "BUILD FAILED — reverting"; git -C upstream/pico-thor-qwen4 checkout "$PREV"; exit 1; }

echo ">>> Regression tests..."
if ./scripts/test-engine.sh; then
    echo ">>> Update validated. Commit the new submodule ref:"
    echo "    git add upstream/pico-thor-qwen4 && git commit -m 'chore: update upstream to $NEW_REF'"
else
    echo ">>> REGRESSION FAILED — reverting upstream to $PREV"
    git -C upstream/pico-thor-qwen4 checkout "$PREV"
    exit 1
fi