#!/usr/bin/env bash
# l08 setup: copies the root module and the regional-stack module into work/ and
# checks the providers can be installed. Nothing is applied.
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
terraform -chdir="$WORK" init -input=false -no-color >/dev/null 2>&1 \
    || { rm -rf "$WORK"; unrunnable "terraform init could not download hashicorp/random and hashicorp/local. Check network access to registry.terraform.io."; }
echo "Ready. Work in work/ (see README.md). Start with: terraform -chdir=work plan"
