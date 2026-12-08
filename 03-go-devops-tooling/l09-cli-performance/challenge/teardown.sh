#!/usr/bin/env bash
# Removes the generated corpus and any profiles in work/. Your code in work/ is kept.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work/corpus"
rm -f "$DRILL_DIR"/work/*.pprof "$DRILL_DIR"/work/*.prof "$DRILL_DIR"/work/trace.out "$DRILL_DIR"/work/*.test
echo "Removed work/corpus and profiles. Delete work/ yourself to start over."
