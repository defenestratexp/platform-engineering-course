#!/usr/bin/env bash
# Builds the broken environment for c2-terraform-perpetual-diff. Idempotent.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
cd "$DRILL_DIR"

rm -rf .terraform terraform.tfstate terraform.tfstate.* .verify.* out
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve >/dev/null

echo
echo "Applied. The ticket is in README.md. Start with: terraform plan"
