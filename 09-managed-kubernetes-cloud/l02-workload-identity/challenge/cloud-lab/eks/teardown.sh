#!/usr/bin/env bash
# m09 l02 ☁ EKS lab teardown: terraform destroy, then check that nothing
# tagged course=platform-engineering is left in the region.
# ☁ untested: validate only.
set -uo pipefail
LAB="$(cd "$(dirname "$0")" && pwd)"
. "$LAB/../../../../../lib/drill.sh"
require_cmd terraform
require_cmd aws
region=$(terraform -chdir="$LAB/infra" output -raw region 2>/dev/null || echo "${AWS_REGION:-us-east-1}")

# The workload has no AWS resources of its own (no LoadBalancer Services), so
# destroying the cluster takes everything with it.
terraform -chdir="$LAB/infra" destroy -input=false -auto-approve || fail "terraform destroy failed; re-run ./teardown.sh."
rm -f "$LAB/.kubeconfig"

# The tagging API can list a just-deleted resource for a few minutes; re-run if so.
left=$(aws resourcegroupstaggingapi get-resources --region "$region" \
    --tag-filters Key=course,Values=platform-engineering \
    --query 'ResourceTagMappingList[].ResourceARN' --output text 2>/dev/null)
[ -z "$left" ] || [ "$left" = "None" ] || fail "still tagged course=platform-engineering in $region (wait a few minutes and re-run, or delete by hand): $left"
roles=$(aws iam list-roles --query "Roles[?starts_with(RoleName, 'wi-lab-')].RoleName" --output text 2>/dev/null)
[ -z "$roles" ] || fail "IAM roles still present: $roles"
pass "nothing tagged course=platform-engineering is left in $region"
