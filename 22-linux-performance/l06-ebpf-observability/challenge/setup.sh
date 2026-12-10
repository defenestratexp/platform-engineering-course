#!/usr/bin/env bash
# l06 setup: copies starter/answers.json to work/. The captured tool output is in data/.
# Nothing is started; no privileges are needed.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
mkdir -p "$DRILL_DIR/work"
if [ -f "$DRILL_DIR/work/answers.json" ]; then
    echo "work/answers.json already exists; leaving it alone."
else
    cp "$DRILL_DIR/starter/answers.json" "$DRILL_DIR/work/answers.json"
    echo "Starter copied to work/answers.json. The captures are in data/."
fi
