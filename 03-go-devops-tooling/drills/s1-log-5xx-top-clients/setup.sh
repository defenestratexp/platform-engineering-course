#!/usr/bin/env bash
# Writes the practice input for s1-log-5xx-top-clients. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample > "$DRILL_DIR/sample/access.log"
echo "Practice log: sample/access.log ($(wc -l < "$DRILL_DIR/sample/access.log") lines). The task is in README.md."
