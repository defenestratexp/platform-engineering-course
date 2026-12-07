#!/usr/bin/env bash
# Writes the practice spec pair for p1-api-breaking-changes. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
rm -rf "$DRILL_DIR/work"; mkdir -p "$DRILL_DIR/work"
python3 -B "$DRILL_DIR/gen.py" sample "$DRILL_DIR/work/sample"
echo "Practice pair: work/sample/old.json and work/sample/new.json."
echo "Try: python3 solve.py work/sample/old.json work/sample/new.json"
