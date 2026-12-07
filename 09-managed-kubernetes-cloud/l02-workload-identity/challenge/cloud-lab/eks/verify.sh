#!/usr/bin/env bash
# m09 l02 ☁ EKS lab verify: the pod reads the object as the reader role.
# ☁ untested: validate only.
set -uo pipefail
LAB="$(cd "$(dirname "$0")" && pwd)"
. "$LAB/../../../../../lib/drill.sh"
require_cmd terraform
require_cmd kubectl
export KUBECONFIG="$LAB/.kubeconfig"
[ -f "$KUBECONFIG" ] || unrunnable "no lab kubeconfig; run ./setup.sh first."
bucket=$(terraform -chdir="$LAB/infra" output -raw bucket 2>/dev/null) || unrunnable "no Terraform outputs; run ./setup.sh first."
role=$(terraform -chdir="$LAB/infra" output -raw reader_role_arn)
kubectl get --raw /readyz >/dev/null 2>&1 || unrunnable "the lab cluster is not reachable."

arn=$(kubectl -n wi-lab exec deploy/reader -- aws sts get-caller-identity --query Arn --output text 2>&1)
info "pod identity: $arn"
role_name=${role##*/}
[[ "$arn" == *":assumed-role/$role_name/"* ]] || fail "the pod is not running as $role_name."
got=$(kubectl -n wi-lab exec deploy/reader -- aws s3 cp "s3://$bucket/hello.txt" - 2>&1) \
    || fail "reading s3://$bucket/hello.txt failed: $(tail -n1 <<<"$got")"
[ "$got" = "workload identity works" ] || fail "unexpected object content: $got"
pass "the pod reads the bucket as $role_name"
