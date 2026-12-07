#!/usr/bin/env bash
# Writes the practice input for s12-old-big-files. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_cmd bash
require_cmd find
rm -rf "$DRILL_DIR/sample"
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample "$DRILL_DIR/sample"
echo "Practice tree: sample/tree (sparse files, so the big ones cost no disk). Try: bash solve.sh sample/tree 7 10M"
echo "The task is in README.md."
