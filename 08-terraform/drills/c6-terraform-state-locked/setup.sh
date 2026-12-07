#!/usr/bin/env bash
# Builds the broken environment for c6-terraform-state-locked. Idempotent.
#
# Starts a local S3-compatible store, applies the previous release into it, then
# leaves the state the way last night's CI run left it.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd curl
require_docker
cd "$DRILL_DIR"
S3=http://127.0.0.1:18333

docker rm -fv drill-c6-s3 >/dev/null 2>&1 || true
rm -rf .terraform terraform.tfstate terraform.tfstate.* .verify.* out
docker pull -q chrislusf/seaweedfs:4.50 >/dev/null
docker run -d --name drill-c6-s3 -p 127.0.0.1:18333:8333 chrislusf/seaweedfs:4.50 \
    server -s3 -dir=/data -ip.bind=0.0.0.0 >/dev/null
wait_for 60 curl -sf -o /dev/null "$S3/" || unrunnable "the local S3 store did not come up (docker logs drill-c6-s3)."
wait_for 30 curl -sf -o /dev/null -X PUT "$S3/tfstate" || unrunnable "could not create the tfstate bucket."

terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve -var release=4.12.0 >/dev/null

# Last night's pipeline run: the agent was rebooted half-way through an apply.
created=$(date -u -d '14 hours ago' +%Y-%m-%dT%H:%M:%S.000000000Z)
id=$(cat /proc/sys/kernel/random/uuid)
printf '{"ID":"%s","Operation":"OperationTypeApply","Info":"","Who":"jenkins@ci-agent-2","Version":"1.10.5","Created":"%s","Path":"tfstate/payments/terraform.tfstate"}' \
    "$id" "$created" \
    | curl -sf -o /dev/null -X PUT --data-binary @- "$S3/tfstate/payments/terraform.tfstate.tflock" \
    || unrunnable "could not write the lock object."

echo
echo "Environment up. The ticket is in README.md. Start with: terraform plan"
