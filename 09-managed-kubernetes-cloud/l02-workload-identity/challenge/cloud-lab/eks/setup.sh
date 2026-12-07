#!/usr/bin/env bash
# m09 l02 ☁ EKS lab setup: terraform apply in infra/, write a separate
# kubeconfig (yours is not touched), apply the workload.
# ☁ untested: validate only. This spends money until ./teardown.sh finishes.
set -euo pipefail
LAB="$(cd "$(dirname "$0")" && pwd)"
. "$LAB/../../../../../lib/drill.sh"
require_cmd terraform
require_cmd aws "Install the AWS CLI v2 and configure credentials (aws configure sso, or a profile)."
require_cmd kubectl
aws sts get-caller-identity >/dev/null 2>&1 || unrunnable "no working AWS credentials (aws sts get-caller-identity fails)."

terraform -chdir="$LAB/infra" init -input=false
terraform -chdir="$LAB/infra" apply -input=false -auto-approve

out() { terraform -chdir="$LAB/infra" output -raw "$1"; }
export KUBECONFIG="$LAB/.kubeconfig"
aws eks update-kubeconfig --name "$(out cluster_name)" --region "$(out region)" --kubeconfig "$KUBECONFIG"
sed -e "s|@ROLE_ARN@|$(out reader_role_arn)|" -e "s|@BUCKET@|$(out bucket)|" "$LAB/manifests/workload.yaml" | kubectl apply -f -
kubectl -n wi-lab rollout status deploy/reader --timeout=300s

cat <<MSG

Ready. Use the lab's kubeconfig:   export KUBECONFIG=$LAB/.kubeconfig
Symptom:  kubectl -n wi-lab exec deploy/reader -- aws s3 cp s3://$(out bucket)/hello.txt -
fails. Find the first broken link (lesson README, "EKS: the same walk"), fix it, and run ./verify.sh.
Finish with ./teardown.sh.
MSG
