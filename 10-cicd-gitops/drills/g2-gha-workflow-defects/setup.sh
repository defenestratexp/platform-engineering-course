#!/usr/bin/env bash
# Builds the review copy for g2-gha-workflow-defects. Idempotent: resets repo/ to the
# workflow as it was submitted for review.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
rm -rf "$DRILL_DIR/repo"
cp -r "$DRILL_DIR/template" "$DRILL_DIR/repo"
echo
echo "The workflow under review is repo/.github/workflows/ci.yml. The request is in README.md."
