#!/usr/bin/env bash
# Builds the broken environment for c4-terraform-dependency-order. Idempotent.
#
# Leaves this directory the way it looks on the laptop of someone who has run
# the config before: generated/ already exists from an earlier run, so plan and
# apply work HERE. The fault only shows on a clean checkout.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
cd "$DRILL_DIR"

rm -rf .terraform terraform.tfstate terraform.tfstate.* .verify.* generated
mkdir -p generated
echo 'https://payments.us-west-2.internal:8443' > generated/endpoint.txt
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve >/dev/null

echo
echo "Environment up, as it looks on a machine that has run this before."
echo "The ticket is in README.md."
