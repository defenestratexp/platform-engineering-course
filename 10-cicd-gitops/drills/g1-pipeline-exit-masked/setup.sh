#!/usr/bin/env bash
# Builds the broken environment for g1-pipeline-exit-masked. Idempotent: resets
# workspace/ to the pipeline as it is in the repo today.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
rm -rf "$DRILL_DIR/workspace"
cp -r "$DRILL_DIR/template" "$DRILL_DIR/workspace"
echo
echo "The pipeline is workspace/pipeline.sh; the stages it calls are in workspace/scripts/."
echo "Reproduce yesterday's build with:  cd workspace && TESTS_FAIL=1 ./pipeline.sh; echo \"exit=\$?\""
