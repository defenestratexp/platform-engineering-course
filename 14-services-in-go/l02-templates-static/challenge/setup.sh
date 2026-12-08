#!/usr/bin/env bash
# l02-templates-static setup: copies the starter into work/, where you build the app.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

nb_copy_starter

echo
echo "Ready. Read README.md, then work in work/."
