#!/usr/bin/env bash
# Removes the generated module libraries. Your checker (work/tf-modules/scripts/) stays.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work/modules" "$DRILL_DIR/work/tf-modules/aws" "$DRILL_DIR/.verify-last" "$DRILL_DIR/__pycache__"
echo "p6 removed. (Your checker in work/tf-modules/scripts/ stays.)"
