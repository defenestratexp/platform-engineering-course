#!/usr/bin/env bash
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "r1 removed. (answers.txt, bisect-test.sh and MY-NOTES.md are yours; they stay.)"
