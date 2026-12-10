#!/usr/bin/env bash
# l02 setup: loads data/billing_export.jsonl into work/bill.db (SQLite; table `export`,
# view `billing`) and copies starter/answers.json to work/. work/ is git-ignored, and your
# answers are never overwritten; the database is rebuilt every time.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import sqlite3, sys; v = tuple(map(int, sqlite3.sqlite_version.split("."))); sys.exit(v < (3, 38, 0))' \
    || unrunnable "python3's SQLite is older than 3.38 (no ->> operator). Use a newer python3."
mkdir -p "$DRILL_DIR/work"
python3 "$DRILL_DIR/tools/load.py" "$DRILL_DIR/data/billing_export.jsonl" "$DRILL_DIR/work/bill.db"
if [ -f "$DRILL_DIR/work/answers.json" ]; then
    echo "work/answers.json already exists; leaving it alone."
else
    cp "$DRILL_DIR/starter/answers.json" "$DRILL_DIR/work/answers.json"
    echo "Starter copied to work/answers.json."
fi
echo
if command -v sqlite3 >/dev/null 2>&1; then
    echo "Next: sqlite3 work/bill.db, then answer in work/answers.json and run ./verify.sh"
else
    echo "Next: query work/bill.db with python3's sqlite3 module (no sqlite3 CLI found), answer in work/answers.json, ./verify.sh"
fi
