#!/usr/bin/env bash
# l07 teardown: everything (module copy, consumer state, test state) lives in work/.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "work/ removed."
