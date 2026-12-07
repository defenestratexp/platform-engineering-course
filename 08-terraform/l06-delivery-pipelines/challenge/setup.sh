#!/usr/bin/env bash
# l06 setup: copies the pipeline draft, the app module and the three environment
# roots into work/. All state is local; nothing is applied here.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
require_cmd flock "It comes with util-linux."
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp -R "$DRILL_DIR/starter/." "$WORK/"
chmod +x "$WORK/pipeline.sh"
# Fail early, and clearly, if the registry can't be reached.
terraform -chdir="$WORK/envs/dev" init -input=false -no-color >/dev/null 2>&1 \
    || { rm -rf "$WORK"; unrunnable "terraform init could not download hashicorp/local and hashicorp/random. Check network access to registry.terraform.io."; }
echo "Ready. Work in work/ (see README.md). Try: API_TOKEN=dummy work/pipeline.sh plan"
