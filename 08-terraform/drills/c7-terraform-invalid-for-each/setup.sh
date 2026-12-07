#!/usr/bin/env bash
# Builds the broken environment for c7-terraform-invalid-for-each. Idempotent.
#
# Applies the config as it was before the refunds service was added, then
# records the three existing config files, which verify checks were never
# replaced.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
cd "$DRILL_DIR"

rm -rf .terraform terraform.tfstate terraform.tfstate.* .verify.* .drill-baseline out
terraform init -input=false >/dev/null
# How it was first brought up, a year ago: suffixes first, then everything.
terraform apply -input=false -auto-approve -var 'services=["billing","ledger","payouts"]' -target=random_id.suffix >/dev/null 2>&1
terraform apply -input=false -auto-approve -var 'services=["billing","ledger","payouts"]' >/dev/null
# name inode mtime, one line per existing file
for f in out/*.conf; do stat -c '%n %i %Y' "$f"; done > .drill-baseline

echo
echo "Applied (billing, ledger, payouts are live). The ticket is in README.md."
echo "Start with: terraform plan"
