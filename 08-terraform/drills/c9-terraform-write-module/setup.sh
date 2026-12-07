#!/usr/bin/env bash
# Prepares c9-terraform-write-module. Idempotent: clears state, rendered files and
# verify leftovers, and downloads the provider. Your *.tf files are left alone.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd python3
cd "$DRILL_DIR"

rm -rf .terraform terraform.tfstate terraform.tfstate.* .verify.* out
terraform init -input=false >/dev/null

echo
echo "Ready. Nothing is broken here: you are writing the module from a spec."
echo "The spec is in README.md. Work loop: terraform validate && terraform plan"
