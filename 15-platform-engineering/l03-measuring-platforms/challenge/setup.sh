#!/usr/bin/env bash
# l03 setup: copies starter/ (a Python skeleton, work/dora) to work/ (git-ignored).
# Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter copied to work/dora."
fi
echo
echo "Next: work/dora sample \$(cat sample/args) | diff - sample/expected.json"
