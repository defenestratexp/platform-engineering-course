#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "r8 removed. (answers.txt and MY-NOTES.md are yours; they stay.)"
