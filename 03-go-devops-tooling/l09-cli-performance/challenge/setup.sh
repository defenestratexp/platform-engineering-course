#!/usr/bin/env bash
# Copies the starter module into work/ and generates the corpus in work/corpus/ (about
# 200 MB of synthetic access logs; deterministic, a second or two). Your work/ code is never
# overwritten: delete work/ yourself if you want to start over.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
command -v go >/dev/null 2>&1 || { echo "Go is not installed: https://go.dev/dl/" >&2; exit 2; }
export GOTOOLCHAIN=local

if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving your code alone."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter module copied to work/."
fi
if [ -d "$DRILL_DIR/work/corpus" ]; then
    echo "work/corpus/ already exists; not regenerating it."
else
    echo "Generating work/corpus/ ..."
    ( cd "$DRILL_DIR/gen" && go run . -out "$DRILL_DIR/work/corpus" -seed 1 -edge )
    du -sh "$DRILL_DIR/work/corpus"
fi
echo "Next: cd work && go build -o logagg . && time ./logagg corpus"
