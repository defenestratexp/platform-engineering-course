#!/usr/bin/env bash
# Writes the practice input for s9-config-diff. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
rm -rf "$DRILL_DIR/sample"
mkdir -p "$DRILL_DIR/sample"
python3 "$DRILL_DIR/gen.py" sample "$DRILL_DIR/sample"
echo "Practice pair: sample/old.json and sample/new.json. Try: python3 solve.py sample/old.json sample/new.json; echo exit=\$?"
echo "The task is in README.md."
