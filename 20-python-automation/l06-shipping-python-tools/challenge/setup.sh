#!/usr/bin/env bash
# 1. creates .venv/ with the pinned build, test, lint and type-check tools (and the tool's
#    runtime dependencies, so mypy and pytest can see them). Network needed the first time.
# 2. creates the namespace m20-l06 on k3d-practice
# 3. copies starter/ to work/ (never overwrites an existing work/)
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
require_kube
m20_venv_create "$DRILL_DIR/requirements-dev.txt"
kc create namespace m20-l06 --dry-run=client -o yaml | kc apply -f - >/dev/null
kc label namespace m20-l06 course=platform-engineering --overwrite >/dev/null
echo "namespace m20-l06 ready on $DRILL_KUBE_CONTEXT"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over."
else
    cp -R "$DRILL_DIR/starter" "$DRILL_DIR/work"
    echo "Starter copied to work/."
fi
cat <<MSG

The tools are in .venv/bin: ruff, mypy, pytest, pip. For example, from work/:
  ../.venv/bin/ruff check . && ../.venv/bin/mypy --strict src && ../.venv/bin/python -m pytest
MSG
