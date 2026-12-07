#!/usr/bin/env bash
# l02 teardown: everything lives in work/ (local files and local state), so remove it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "work/ removed."
