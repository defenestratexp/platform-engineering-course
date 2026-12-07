#!/usr/bin/env bash
# l05 teardown: everything lives in work/, so remove it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "work/ removed."
