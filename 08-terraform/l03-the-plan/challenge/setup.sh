#!/usr/bin/env bash
# l03 setup: puts a stub work/plan-gate in place and a sandbox configuration in
# work/sandbox/, applied with fixtures/sandbox/base.tfvars, so you can make real plans to
# test your gate against. Only the hashicorp/random provider; no cloud.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"

_cache_base=${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}
if [ -d "$_cache_base" ]; then
    export TF_PLUGIN_CACHE_DIR="$_cache_base/course-m08-l03"
    mkdir -p "$TF_PLUGIN_CACHE_DIR"
fi

if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK/sandbox"
cp -R "$DRILL_DIR/starter/." "$WORK/"
cp "$DRILL_DIR/fixtures/sandbox/main.tf" "$DRILL_DIR/fixtures/sandbox/base.tfvars" "$WORK/sandbox/"
cp "$DRILL_DIR/fixtures/policy.json" "$WORK/"

echo "==> terraform init (work/sandbox)"
if ! terraform -chdir="$WORK/sandbox" init -input=false -no-color >"$WORK/.init.log" 2>&1; then
    tail -5 "$WORK/.init.log" >&2
    rm -rf "$WORK"
    unrunnable "terraform init failed: it needs to download hashicorp/random from registry.terraform.io."
fi
rm -f "$WORK/.init.log"
echo "==> applying the sandbox with base.tfvars"
terraform -chdir="$WORK/sandbox" apply -input=false -auto-approve -no-color -var-file=base.tfvars >/dev/null

cat <<'MSG'

Ready. Write work/plan-gate (see README.md). Make a plan to test it with, for example:
  cd work/sandbox
  terraform plan -var-file=base.tfvars -var db_password_length=32 -out=plan.out
  terraform show -json plan.out > plan.json
  ../plan-gate ../policy.json plan.json; echo "exit $?"
MSG
