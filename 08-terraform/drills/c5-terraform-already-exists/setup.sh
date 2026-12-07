#!/usr/bin/env bash
# Builds the broken environment for c5-terraform-already-exists. Idempotent.
#
# Recreates the "hand-made in an incident" network with a live container on it,
# then records the network's ID: verify checks the same network is still there.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_docker
cd "$DRILL_DIR"

docker rm -f drill-c5-ledger >/dev/null 2>&1 || true
docker network rm drill-c5-payments >/dev/null 2>&1 || true
docker volume rm drill-c5-payments-data >/dev/null 2>&1 || true
rm -rf .terraform terraform.tfstate terraform.tfstate.* .verify.* .setup-network-id

docker network create --driver bridge --subnet 172.31.250.0/24 --gateway 172.31.250.1 \
    --label team=payments --label created-by=incident-0314 drill-c5-payments >/dev/null
docker pull -q busybox:1.37 >/dev/null
docker run -d --name drill-c5-ledger --network drill-c5-payments --restart unless-stopped \
    busybox:1.37 sh -c 'trap "exit 0" TERM; while true; do sleep 5 & wait $!; done' >/dev/null
docker network inspect -f '{{.Id}}' drill-c5-payments > .setup-network-id

terraform init -input=false >/dev/null
echo
echo "Environment up. The ticket is in README.md. Start with: terraform plan"
