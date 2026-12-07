#!/usr/bin/env bash
# Builds the broken environment for c1-terraform-blast-radius. Idempotent.
#
# Applies the config as it was BEFORE the teammate's PR (four services), so state
# holds the live signing keys. The working tree is the config AFTER the PR.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd python3
cd "$DRILL_DIR"

rm -rf .terraform terraform.tfstate terraform.tfstate.* .verify.* rendered .drill-baseline.json
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve \
    -var='services=["auth","billing","catalog","search"]' >/dev/null

# Record the live keys, so verify.sh can tell whether any were regenerated.
terraform output -json signing_keys > .drill-baseline.json

echo
echo "Environment up: four services live, with their signing keys in state."
echo "The ticket is in README.md. Start with: terraform plan"
