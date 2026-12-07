#!/usr/bin/env bash
# Writes the practice input for s11-fs-usage-check. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_cmd bash
rm -rf "$DRILL_DIR/sample"
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample "$DRILL_DIR/sample"
echo "Practice input: sample/df.txt and sample/df-inodes.txt (or your own: df -P | bash solve.sh). Try: bash solve.sh < sample/df.txt; echo exit=\$?"
echo "The task is in README.md."
