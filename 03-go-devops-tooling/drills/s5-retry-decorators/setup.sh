#!/usr/bin/env bash
# Writes the practice scenarios for s5-retry-decorators. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample > "$DRILL_DIR/sample/scenarios.txt"
echo "Practice scenarios: sample/scenarios.txt. The task is in README.md."
