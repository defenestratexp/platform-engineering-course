#!/usr/bin/env bash
# l03 setup: copies the three answer templates to work/. Your work is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
mkdir -p "$DRILL_DIR/work"
for f in firewall.json ipplan.json vpcsc.json; do
    if [ -f "$DRILL_DIR/work/$f" ]; then
        echo "work/$f already exists; leaving it alone."
    else
        cp "$DRILL_DIR/starter/$f" "$DRILL_DIR/work/$f"
        echo "Copied starter/$f to work/$f."
    fi
done
echo
echo "Read net/*.json, fill in work/firewall.json, work/ipplan.json and work/vpcsc.json, then ./verify.sh"
