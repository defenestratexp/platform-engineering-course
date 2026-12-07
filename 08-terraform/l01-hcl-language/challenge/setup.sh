#!/usr/bin/env bash
# l01 setup: copies the starter files into work/. Nothing is applied; you write the
# configuration. Only the hashicorp/local provider is pinned; no cloud.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp -R "$DRILL_DIR/starter/." "$WORK/"
echo "Ready. Write your configuration in $WORK (see README.md), then:"
echo "  terraform -chdir=work init"
echo "  terraform -chdir=work apply -var-file=../fixtures/basic.tfvars"
