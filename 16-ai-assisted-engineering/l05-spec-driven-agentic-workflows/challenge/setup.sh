#!/usr/bin/env bash
# Copies the starter module (a main package stub, a sample spec and a sample git log
# export) into work/ (git-ignored). Your work/ is never overwritten: delete it yourself
# to start over.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
    exit 0
fi
cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
echo "Starter copied to work/. cd work && go run . -spec spec.md -parallel 2 -log gitlog.json"
