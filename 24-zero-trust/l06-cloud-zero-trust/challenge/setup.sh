#!/usr/bin/env bash
# l06 setup: makes sure terraform is available (pinned download into .cache/ if needed),
# copies the starter configuration to work/ and runs terraform init there, which downloads
# the pinned Google provider once into .cache/plugins/. No credentials, nothing is created.
# Your work is never overwritten.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
. "$DRILL_DIR/tools.sh"
need_terraform
if [ -f "$DRILL_DIR/work/main.tf" ]; then
    echo "work/ already exists; leaving it alone."
else
    mkdir -p "$DRILL_DIR/work"
    cp -R "$DRILL_DIR/starter/." "$DRILL_DIR/work/"
    echo "Copied starter/ to work/."
fi
mkdir -p "$DRILL_DIR/.cache/plugins"
echo "terraform init (downloads the Google provider the first time, about 100 MB)..."
TF_PLUGIN_CACHE_DIR="$DRILL_DIR/.cache/plugins" "$TERRAFORM" -chdir="$DRILL_DIR/work" init -input=false -backend=false >/dev/null \
    || { echo "terraform init failed (offline?)" >&2; exit 2; }
echo
echo "terraform: $TERRAFORM"
echo "Try:  $TERRAFORM -chdir=work plan      (a plan only: the provider has a fake token; never apply)"
echo "Then fix work/main.tf to meet the contract in README.md and run ./verify.sh"
