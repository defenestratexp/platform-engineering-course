#!/usr/bin/env bash
# l05 setup: copies the gate stub and the example repository into work/.
# Everything is local: terraform_data stands in for cloud resources, so no
# provider downloads and no credentials are needed.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp "$DRILL_DIR/starter/ci.sh" "$WORK/ci.sh"
chmod +x "$WORK/ci.sh"
cp -R "$DRILL_DIR/starter/repo" "$WORK/repo"
echo "Ready. Implement work/ci.sh, then try it: work/ci.sh work/repo"
