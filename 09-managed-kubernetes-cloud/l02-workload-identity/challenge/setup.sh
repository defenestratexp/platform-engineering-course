#!/usr/bin/env bash
# l02 setup: copies the answer template into work/. The scenarios are read-only
# fixtures in scenarios/; nothing touches a cloud or a cluster.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp "$DRILL_DIR/starter/answers.txt" "$WORK/answers.txt"
echo "Ready. Read README.md, then fill in work/answers.txt (fix documents go in work/ too)."
