#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
rm -rf .terraform .terraform.lock.hcl terraform.tfstate terraform.tfstate.* \
    .verify.* .drill-baseline.json .pre-refactor
echo "Removed state, providers and verify leftovers. Your edits to *.tf are kept;"
echo "'git checkout -- .' puts the starter back."
