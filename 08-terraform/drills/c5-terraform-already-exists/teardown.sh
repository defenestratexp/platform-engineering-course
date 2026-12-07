#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
docker rm -f drill-c5-ledger >/dev/null 2>&1 || true
docker network rm drill-c5-payments >/dev/null 2>&1 || true
docker volume rm drill-c5-payments-data >/dev/null 2>&1 || true
rm -rf .terraform .terraform.lock.hcl terraform.tfstate terraform.tfstate.* .verify.* .setup-network-id
echo "Removed the network, container, volume, state and providers. Your edits to *.tf are kept;"
echo "'git checkout -- main.tf' puts the original config back."
