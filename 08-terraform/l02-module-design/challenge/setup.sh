#!/usr/bin/env bash
# l02 setup: applies the copy-pasted configuration (starter/main.tf) in work/ so there is
# real state to refactor, and records each stack's identity for verify.sh.
# Only local providers (random, local); no cloud.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"

_cache_base=${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}
if [ -d "$_cache_base" ]; then
    export TF_PLUGIN_CACHE_DIR="$_cache_base/course-m08-l02"
    mkdir -p "$TF_PLUGIN_CACHE_DIR"
fi

if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp -R "$DRILL_DIR/starter/." "$WORK/"

echo "==> terraform init"
if ! terraform -chdir="$WORK" init -input=false -no-color >"$WORK/.init.log" 2>&1; then
    tail -5 "$WORK/.init.log" >&2
    rm -rf "$WORK"
    unrunnable "terraform init failed: it needs to download hashicorp/random and hashicorp/local from registry.terraform.io."
fi
rm -f "$WORK/.init.log"
echo "==> applying the copy-pasted stacks"
terraform -chdir="$WORK" apply -input=false -auto-approve -no-color >/dev/null

# Each stack's identity, by team: verify.sh checks none of it changes.
terraform -chdir="$WORK" show -json | jq '
  [.values.root_module.resources[]] as $r
  | { suffix:  ([$r[] | select(.type == "random_id")      | {key: .values.keepers.service, value: .values.hex}] | from_entries),
      service: ([$r[] | select(.type == "terraform_data") | {key: (.name | sub("_service$"; "")), value: .values.id}] | from_entries),
      names:   .values.outputs.service_names.value }' >"$WORK/.ids-at-setup.json"

echo
echo "Ready. The copy-pasted configuration is applied in $WORK. Refactor it (see README.md)."
echo "Check with: terraform -chdir=work plan"
