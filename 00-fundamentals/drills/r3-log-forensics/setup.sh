#!/usr/bin/env bash
# Builds the drill repo for r3-log-forensics. Idempotent: deletes and rebuilds work/.
#
# work/payments  a repo with a scripted history (fixed authors and dates, so the commit
#             hashes are the same on every host)
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd python3
rm -rf "$DRILL_DIR/work"; mkdir -p "$DRILL_DIR/work"
python3 -B "$DRILL_DIR/build.py" "$DRILL_DIR/work/payments" "$DRILL_DIR/../../../lib"
echo
echo "Repo ready: cd $DRILL_DIR/work/payments"
echo "The questions are in README.md. Answers go in answers.txt."
