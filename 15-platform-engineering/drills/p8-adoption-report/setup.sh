#!/usr/bin/env bash
# Writes practice audit logs for p8-adoption-report. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
rm -rf "$DRILL_DIR/work"; mkdir -p "$DRILL_DIR/work"
set -- $(python3 -B "$DRILL_DIR/gen.py" sample "$DRILL_DIR/work/sample")
echo "Practice data: work/sample/audit/ and work/sample/teams.json."
echo "Try: python3 solve.py work/sample/audit work/sample/teams.json $1 $2"
