#!/usr/bin/env bash
# f08 setup: builds work/ with real state from the old configuration, then puts
# the refactored configuration in place. Only local providers; no cloud.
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
cp "$DRILL_DIR/starter/before/main.tf" "$WORK/main.tf"

echo "==> applying the pre-refactor configuration to create state"
terraform -chdir="$WORK" init -input=false -no-color >/dev/null \
    || unrunnable "terraform init failed (it needs to download hashicorp/local and hashicorp/random)."
terraform -chdir="$WORK" apply -input=false -auto-approve -no-color >/dev/null

# Remember the suffixes as they are now, by service name. verify.sh checks they survive.
terraform -chdir="$WORK" show -json \
    | jq '[.values.root_module.resources[] | select(.type == "random_id")
           | {key: .values.keepers.service, value: .values.hex}] | from_entries' \
    > "$WORK/.suffixes-at-setup.json"

echo "==> putting the refactored configuration in place"
cp "$DRILL_DIR/starter/after/main.tf" "$WORK/main.tf"

echo
echo "Ready. Work in $WORK (see README.md). Start with: terraform -chdir=work plan"
