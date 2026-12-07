#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
rm -rf .terraform .terraform.lock.hcl terraform.tfstate terraform.tfstate.* \
    .verify.* .drill-baseline.json rendered
echo "Removed state, providers and rendered files. Your edits to *.tf are kept;"
echo "'git checkout -- main.tf' puts the broken config back."
