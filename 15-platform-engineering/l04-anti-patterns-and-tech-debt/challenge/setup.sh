#!/usr/bin/env bash
# l04 setup: copies starter/review.json to work/ (git-ignored). The review pack in pack/
# is read-only input. Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter review copied to work/review.json."
fi
echo
echo "Next: read pack/ (start with design.md and taxonomy.md), fill in work/review.json, ./verify.sh"
