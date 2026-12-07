#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
rm -rf .terraform .terraform.lock.hcl terraform.tfstate terraform.tfstate.* .verify.* out
echo "Removed state, providers, rendered files and verify leftovers. Your *.tf files are kept;"
echo "'git checkout -- .' puts the starter back."
