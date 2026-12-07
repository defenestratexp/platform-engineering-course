#!/usr/bin/env bash
# Writes the practice input for s13-backup-retention. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_cmd bash
rm -rf "$DRILL_DIR/sample"
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample "$DRILL_DIR/sample"
echo "Practice directory: sample/backups (re-run ./setup.sh to put back what you delete). Try: bash solve.sh -n sample/backups"
echo "The task is in README.md."
