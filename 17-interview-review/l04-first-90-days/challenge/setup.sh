#!/usr/bin/env bash
# l04 setup: copies starter/ramp-plan.yaml to work/ (git-ignored). The Larkspur snapshot in
# snapshot/ is read-only input. Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR/starter/ramp-plan.yaml" "$DRILL_DIR/work/ramp-plan.yaml"
    echo "Starter plan copied to work/ramp-plan.yaml."
fi
echo
echo "Next: read snapshot/ (start with README.md), fill in work/ramp-plan.yaml, ./verify.sh"
