#!/usr/bin/env bash
# l06 teardown: everything (state, plans, output files) lives in work/, so remove it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
chmod -R u+w "$DRILL_DIR/work" 2>/dev/null
rm -rf "$DRILL_DIR/work"
echo "work/ removed."
