#!/usr/bin/env bash
# l01 setup: copies the repository under review into work/. Offline.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp -R "$DRILL_DIR/starter/." "$WORK/"
echo "Ready. The pipeline under review is in work/.github (see README.md)."
