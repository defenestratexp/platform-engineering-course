#!/usr/bin/env bash
# l04 teardown: everything lives in work/ (three local states and one file), so remove it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "work/ removed."
