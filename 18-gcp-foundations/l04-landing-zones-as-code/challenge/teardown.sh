#!/usr/bin/env bash
# l04 teardown: removes work/ (your stage, its .terraform and any local state).
# The pinned terraform in .cache/ is kept; delete .cache/ too if you want it gone.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "work/ removed (.cache/ kept)."
