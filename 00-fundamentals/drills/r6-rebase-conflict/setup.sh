#!/usr/bin/env bash
# Builds the drill repo for r6-rebase-conflict. Idempotent: deletes and rebuilds work/.
#
# work/rate-limiter  main has moved on since you branched feature/jitter
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
rm -rf "$DRILL_DIR/work"; mkdir -p "$DRILL_DIR/work"
python3 -B "$DRILL_DIR/build.py" "$DRILL_DIR/work/rate-limiter" "$DRILL_DIR/../../../lib"
git -C "$DRILL_DIR/work/rate-limiter" rev-parse main > "$DRILL_DIR/work/.main-tip"
echo
echo "Repo ready: cd $DRILL_DIR/work/rate-limiter   (you are on feature/jitter)"
echo "The task is in README.md."
