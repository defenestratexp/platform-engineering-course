#!/usr/bin/env bash
# Writes the practice input for s8-rate-limiter. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
rm -rf "$DRILL_DIR/sample"
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample "$DRILL_DIR/sample" > "$DRILL_DIR/sample/scenarios.txt"
echo "Practice input: sample/scenarios.txt. Try: python3 solve.py < sample/scenarios.txt"
echo "The task is in README.md."
