#!/usr/bin/env bash
# Builds the practice repo for r7-log-stats-script. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_cmd git
rm -rf "$DRILL_DIR/work"; mkdir -p "$DRILL_DIR/work"
python3 -B "$DRILL_DIR/gen.py" sample "$DRILL_DIR/work/sample" >/dev/null
echo "Practice repo: work/sample. Try: python3 solve.py work/sample"
echo "The task is in README.md."
