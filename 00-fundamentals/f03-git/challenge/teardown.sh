#!/usr/bin/env bash
# Removes everything setup.sh created.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "f03 torn down."
