#!/usr/bin/env bash
# l06 setup: copies the answer template to work/. The logs in logs/ are read-only evidence.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
if [ -f "$DRILL_DIR/work/answers.json" ]; then
    echo "work/answers.json already exists; leaving it alone."
else
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR/starter/answers.json" "$DRILL_DIR/work/"
    echo "Copied the answer template to work/answers.json."
fi
n=$(python3 -c 'import glob, json, sys; print(sum(len(json.load(open(f))) for f in glob.glob(sys.argv[1] + "/logs/*.json")))' "$DRILL_DIR")
echo "logs/ holds $n audit log entries from four projects. Start with the ticket in README.md."
