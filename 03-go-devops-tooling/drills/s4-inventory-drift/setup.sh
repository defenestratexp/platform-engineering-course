#!/usr/bin/env bash
# Writes the practice input for s4-inventory-drift. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample > "$DRILL_DIR/sample/inventory.txt"
echo "Practice dump: sample/inventory.txt ($(wc -l < "$DRILL_DIR/sample/inventory.txt") lines). The task is in README.md."
