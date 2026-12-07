#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work" "$DRILL_DIR/.verify-last" "$DRILL_DIR/__pycache__"
echo "p1 removed. (solve.py and MY-NOTES.md are yours; they stay.)"
