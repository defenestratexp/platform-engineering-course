#!/usr/bin/env bash
# l07 setup: copies the module and its consumer into work/, applies the consumer
# so it has real (local) state, and keeps a copy of that state for verify.sh.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
require_cmd python3
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh first for a clean start." >&2
    exit 1
fi
mkdir -p "$WORK"
cp -R "$DRILL_DIR/starter/modules" "$DRILL_DIR/starter/consumer" "$WORK/"
mkdir -p "$WORK/modules/subnets/tests"

echo "==> applying the consumer with the current module"
terraform -chdir="$WORK/consumer" init -input=false -no-color >/dev/null 2>&1 \
    || { rm -rf "$WORK"; unrunnable "terraform init could not download hashicorp/random. Check network access to registry.terraform.io."; }
terraform -chdir="$WORK/consumer" apply -input=false -auto-approve -no-color >/dev/null
cp "$WORK/consumer/terraform.tfstate" "$WORK/.state-at-setup.tfstate"

echo
echo "Ready. Tests go in work/modules/subnets/tests/. Run them with:"
echo "  terraform -chdir=work/modules/subnets init && terraform -chdir=work/modules/subnets test"
