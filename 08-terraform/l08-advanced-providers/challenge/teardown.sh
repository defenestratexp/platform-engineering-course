#!/usr/bin/env bash
# l08 teardown: everything (state, out/ files) lives in work/, so remove it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "work/ removed."
