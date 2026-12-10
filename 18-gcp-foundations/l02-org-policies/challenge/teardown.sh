#!/usr/bin/env bash
# l02 teardown: everything the learner made lives in work/.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work" "$DRILL_DIR/tools/__pycache__"
echo "work/ removed."
