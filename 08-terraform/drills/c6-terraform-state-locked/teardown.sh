#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
docker rm -fv drill-c6-s3 >/dev/null 2>&1 || true
rm -rf .terraform .terraform.lock.hcl terraform.tfstate terraform.tfstate.* .verify.* out
echo "Removed the S3 store (and the state in it), providers and generated files. Your edits"
echo "to *.tf are kept; 'git checkout -- .' puts the original config back."
