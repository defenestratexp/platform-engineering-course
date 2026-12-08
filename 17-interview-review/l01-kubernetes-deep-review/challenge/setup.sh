#!/usr/bin/env bash
# l01 setup: copies starter/answers.yaml to work/ (git-ignored). Your work/ is never
# overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -d "$DRILL_DIR/work" ]; then
    echo "work/ already exists; leaving it alone. Delete it to start over." >&2
else
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR/starter/answers.yaml" "$DRILL_DIR/work/answers.yaml"
    echo "Blank answer sheet copied to work/answers.yaml."
fi
echo
echo "Next: read questions.yaml, answer in work/answers.yaml, ./verify.sh"
