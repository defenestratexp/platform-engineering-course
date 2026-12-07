#!/usr/bin/env bash
# Removes generated files. Leaves your solve.py and MY-NOTES.md alone.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/sample" "$DRILL_DIR/.verify-last" "$DRILL_DIR/__pycache__"
