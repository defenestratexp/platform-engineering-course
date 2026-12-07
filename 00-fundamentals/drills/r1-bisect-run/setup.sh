#!/usr/bin/env bash
# Builds the drill repo for r1-bisect-run. Idempotent: deletes and rebuilds work/.
#
# work/shopcart  a 200-commit repo with a scripted history (fixed authors and dates, so
#                the commit hashes are the same on every host)
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
rm -rf "$DRILL_DIR/work"; mkdir -p "$DRILL_DIR/work"
python3 -B "$DRILL_DIR/build.py" "$DRILL_DIR/work/shopcart" "$DRILL_DIR/../../../lib"
git -C "$DRILL_DIR/work/shopcart" rev-parse HEAD > "$DRILL_DIR/work/.tip"
echo
echo "Repo ready: cd $DRILL_DIR/work/shopcart"
echo "The task is in README.md. Answers go in answers.txt, your script in bisect-test.sh."
