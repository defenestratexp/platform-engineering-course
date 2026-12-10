#!/usr/bin/env bash
# l01 setup: copies the exported policies to work/policies.json for you to fix.
# Your work is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
mkdir -p "$DRILL_DIR/work"
if [ -f "$DRILL_DIR/work/policies.json" ]; then
    echo "work/policies.json already exists; leaving it alone."
else
    cp "$DRILL_DIR/starter/policies.json" "$DRILL_DIR/work/policies.json"
    echo "Copied starter/policies.json to work/policies.json."
fi
echo
echo "Try:  python3 tools/iamsim.py validate"
echo "      python3 tools/iamsim.py check user:ivan@example.com storage.objects.get projects/_/buckets/shop-prod-orders"
echo "Then fix work/policies.json and run ./verify.sh"
