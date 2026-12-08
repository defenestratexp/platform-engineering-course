#!/usr/bin/env bash
# l03 setup: copies the design template to work/design.md (git-ignored). Your work/ is
# never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR/starter/design.md" "$DRILL_DIR/work/design.md"
    echo "Design template copied to work/design.md."
fi
echo
echo "Next: read prompt.md and inputs.yaml, write work/design.md, ./verify.sh"
