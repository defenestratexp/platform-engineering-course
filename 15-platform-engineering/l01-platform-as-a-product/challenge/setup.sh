#!/usr/bin/env bash
# l01 setup: copies starter/roadmap.json to work/ (git-ignored). The scenario pack in
# scenario/ is read-only input. Your work/ is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter roadmap copied to work/roadmap.json."
fi
echo
echo "Next: read scenario/, write your analysis (any language) in work/, fill in work/roadmap.json, ./verify.sh"
