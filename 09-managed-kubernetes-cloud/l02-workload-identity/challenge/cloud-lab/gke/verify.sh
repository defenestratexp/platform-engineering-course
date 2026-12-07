#!/usr/bin/env bash
# m09 l02 ☁ GKE lab verify: the pod can read the object as the reader GSA.
# ☁ untested: validate only.
set -uo pipefail
LAB="$(cd "$(dirname "$0")" && pwd)"
. "$LAB/../../../../../lib/drill.sh"
require_cmd terraform
require_cmd kubectl
export KUBECONFIG="$LAB/.kubeconfig"
[ -f "$KUBECONFIG" ] || unrunnable "no lab kubeconfig; run ./setup.sh first."
bucket=$(terraform -chdir="$LAB/infra" output -raw bucket 2>/dev/null) || unrunnable "no Terraform outputs; run ./setup.sh first."
gsa=$(terraform -chdir="$LAB/infra" output -raw reader_gsa)
kubectl get --raw /readyz >/dev/null 2>&1 || unrunnable "the lab cluster is not reachable."

who=$(kubectl -n wi-lab exec deploy/reader -- curl -s -H 'Metadata-Flavor: Google' \
    http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/email 2>/dev/null)
info "metadata server identity: ${who:-<none>}"
[ "$who" = "$gsa" ] || fail "the pod is not getting the reader GSA's identity."
got=$(kubectl -n wi-lab exec deploy/reader -- gcloud storage cat "gs://$bucket/hello.txt" 2>&1) \
    || fail "reading gs://$bucket/hello.txt failed: $(tail -n1 <<<"$got")"
[ "$got" = "workload identity works" ] || fail "unexpected object content: $got"
pass "the pod reads the bucket as $gsa"
