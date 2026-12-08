#!/usr/bin/env bash
# Copies the starter module (a main package, a sample catalog and policy) into work/
# (git-ignored). Your work/ is never overwritten: delete it yourself to start over.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
    exit 0
fi
cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
echo "Starter copied to work/. cd work && go build -o catalog-mcp . && ./catalog-mcp -catalog catalog.json -policy slo-policy.md"
