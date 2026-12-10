#!/usr/bin/env bash
# l04 setup: copies starter/commitments.json to work/ (git-ignored). data/ is read-only.
# Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR/starter/commitments.json" "$DRILL_DIR/work/commitments.json"
    echo "Starter copied to work/commitments.json."
fi
echo
echo "Next: read data/pricing.json and data/plans.md, analyse data/*.csv, fill in work/commitments.json, ./verify.sh"
