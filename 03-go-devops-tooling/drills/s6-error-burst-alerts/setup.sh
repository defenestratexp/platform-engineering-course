#!/usr/bin/env bash
# Writes the practice input for s6-error-burst-alerts. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample > "$DRILL_DIR/sample/events.log"
echo "Practice stream: sample/events.log ($(wc -l < "$DRILL_DIR/sample/events.log") lines). Try: python3 solve.py 60 3 < sample/events.log"
