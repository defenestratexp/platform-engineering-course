#!/usr/bin/env bash
# Creates .venv/ with the pinned pytest and pytest-cov (network needed the first time) and
# copies starter/ to work/ (never overwrites an existing work/).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
m20_venv_create "$DRILL_DIR/requirements.txt"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter copied to work/. Try: cd work && ../.venv/bin/python -m pytest -v"
fi
