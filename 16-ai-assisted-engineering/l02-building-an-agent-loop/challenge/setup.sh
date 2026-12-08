#!/usr/bin/env bash
# Copies the starter module into work/ (git-ignored), with the shared fake model API in
# work/internal/fakellm so your own tests can use it. Your work/ is never overwritten:
# delete it yourself to start over.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
    exit 0
fi
cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
mkdir -p "$DRILL_DIR/work/internal/fakellm"
cp "$DRILL_DIR/../../lib-fakellm/fakellm.go" "$DRILL_DIR/work/internal/fakellm/"
echo "Starter module copied to work/. cd work && go test ./..."
