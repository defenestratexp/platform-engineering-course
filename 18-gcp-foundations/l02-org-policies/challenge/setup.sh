#!/usr/bin/env bash
# l02 setup: copies the current org policy set and custom constraint to work/ for you to fix.
# Your work is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
mkdir -p "$DRILL_DIR/work"
for f in policies.json custom-constraints.json; do
    if [ -f "$DRILL_DIR/work/$f" ]; then
        echo "work/$f already exists; leaving it alone."
    else
        cp "$DRILL_DIR/starter/$f" "$DRILL_DIR/work/$f"
        echo "Copied starter/$f to work/$f."
    fi
done
echo
echo "Try:  python3 tools/orgpolicy.py check spec/cases.json"
echo "      python3 tools/orgpolicy.py effective projects/data-eu-prod gcp.resourceLocations"
echo "Then fix work/ and run ./verify.sh"
