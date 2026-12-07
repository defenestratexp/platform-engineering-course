#!/usr/bin/env bash
# l03 teardown: everything lives in work/ (your gate, the sandbox and its local state).
# Copy work/plan-gate somewhere first if you want to keep it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
rm -rf "$DRILL_DIR/work"
echo "work/ removed."
