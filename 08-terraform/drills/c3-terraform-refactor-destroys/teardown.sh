#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
rm -rf .terraform .terraform.lock.hcl terraform.tfstate terraform.tfstate.* \
    .verify.* .drill-baseline.json .pre-refactor modules/storage/.terraform
echo "Removed state and providers. Your edits to *.tf are kept;"
echo "'git checkout -- main.tf modules' puts the PR back as it was."
