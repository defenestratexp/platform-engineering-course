#!/usr/bin/env bash
# l01 setup: copies starter/showback.json to work/ (git-ignored). data/ is read-only input.
# Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR/starter/showback.json" "$DRILL_DIR/work/showback.json"
    echo "Starter copied to work/showback.json."
fi
echo
echo "Next: read data/ (start with allocation_policy.json), fill in work/showback.json, ./verify.sh"
