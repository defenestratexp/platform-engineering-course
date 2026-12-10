#!/usr/bin/env bash
# l04 setup: makes sure terraform is available (pinned download into .cache/ if needed),
# copies the starter stage to work/ and runs terraform init there (offline: no providers).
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
"$TERRAFORM" -chdir="$DRILL_DIR/work" init -input=false -backend=false >/dev/null
echo
echo "terraform: $TERRAFORM"
echo "Try:  $TERRAFORM -chdir=work plan     (reads ../requests and ../stage-outputs)"
echo "Then fix work/ to meet the contract in README.md and run ./verify.sh"
