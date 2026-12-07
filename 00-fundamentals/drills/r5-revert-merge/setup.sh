#!/usr/bin/env bash
# Builds the drill repos for r5-revert-merge. Idempotent: deletes and rebuilds work/.
#
# work/origin.git  bare repo standing in for the hosted remote; main is protected
#                  (no force-push, no branch deletion), like a real hosted main
# work/notifier    your clone
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
rm -rf "$DRILL_DIR/work"; mkdir -p "$DRILL_DIR/work"
python3 -B "$DRILL_DIR/build.py" "$DRILL_DIR/work" "$DRILL_DIR/../../../lib"
git -C "$DRILL_DIR/work/origin.git" rev-parse main > "$DRILL_DIR/work/.origin-tip"
echo
echo "Repo ready: cd $DRILL_DIR/work/notifier"
echo "The task is in README.md."
