#!/usr/bin/env bash
# l06 setup: copies the decisions template into work/. Offline: nothing touches a cloud.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "Python's yaml module is missing (pip install pyyaml, or apt install python3-yaml)."
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp "$DRILL_DIR/starter/decisions.yaml" "$WORK/"
echo "Ready. Read README.md and inputs/, then fill in work/decisions.yaml."
