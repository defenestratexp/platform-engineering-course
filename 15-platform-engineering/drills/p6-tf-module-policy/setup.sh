#!/usr/bin/env bash
# Writes the practice libraries for p6-tf-module-policy. Idempotent, and never touches your
# checker in work/tf-modules/scripts/.
#   work/modules                 the small worked-example library from README.md
#   work/tf-modules/aws/modules  the "real" library the checker must also run on
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
W="$DRILL_DIR/work"
rm -rf "$W/modules" "$W/tf-modules/aws"; mkdir -p "$W/tf-modules/scripts"
python3 -B "$DRILL_DIR/gen.py" sample "$W/modules"
python3 -B "$DRILL_DIR/gen.py" library "$W/tf-modules/aws/modules"
echo "Practice library: work/modules. The module library repo: work/tf-modules."
echo "Your checker goes in work/tf-modules/scripts/check-modules.py (or .sh)."
echo "Try: python3 work/tf-modules/scripts/check-modules.py work/modules"
