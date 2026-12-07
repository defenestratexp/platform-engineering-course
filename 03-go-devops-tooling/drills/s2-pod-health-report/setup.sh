#!/usr/bin/env bash
# Writes the practice input for s2-pod-health-report. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample > "$DRILL_DIR/sample/pods.json"
echo "Practice input: sample/pods.json ($(wc -l < "$DRILL_DIR/sample/pods.json") lines of JSON). The task is in README.md."
