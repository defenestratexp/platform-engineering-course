#!/usr/bin/env bash
# l06 setup: copies starter/guardrail.yaml and starter/alerts.json to work/ (git-ignored).
# Nothing is created in the cluster: you apply your own policy. Your work/ is never
# overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$DRILL_DIR/work"
for f in guardrail.yaml alerts.json; do
    if [ -f "$DRILL_DIR/work/$f" ]; then
        echo "work/$f already exists; leaving it alone."
    else
        cp "$DRILL_DIR/starter/$f" "$DRILL_DIR/work/$f"
        echo "Starter copied to work/$f."
    fi
done
echo
echo "Next: write the policy in work/guardrail.yaml and apply it; fill in work/alerts.json; ./verify.sh"
