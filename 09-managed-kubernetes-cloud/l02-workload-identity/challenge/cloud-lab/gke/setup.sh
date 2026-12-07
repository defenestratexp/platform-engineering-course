#!/usr/bin/env bash
# m09 l02 ☁ GKE lab setup: terraform apply in infra/, fetch credentials into a
# separate kubeconfig (yours is not touched), apply the workload.
# ☁ untested: validate only. This spends money until ./teardown.sh finishes.
set -euo pipefail
LAB="$(cd "$(dirname "$0")" && pwd)"
. "$LAB/../../../../../lib/drill.sh"
require_cmd terraform
require_cmd gcloud "Install the Google Cloud CLI and run: gcloud auth login && gcloud auth application-default login"
require_cmd kubectl
[ -n "${TF_VAR_project_id:-}" ] || unrunnable "set TF_VAR_project_id to the project to build in (export TF_VAR_project_id=my-sandbox-project)."
gcloud services enable container.googleapis.com storage.googleapis.com iam.googleapis.com \
    --project "$TF_VAR_project_id" >/dev/null

terraform -chdir="$LAB/infra" init -input=false
terraform -chdir="$LAB/infra" apply -input=false -auto-approve

out() { terraform -chdir="$LAB/infra" output -raw "$1"; }
export KUBECONFIG="$LAB/.kubeconfig"
gcloud container clusters get-credentials "$(out cluster_name)" --zone "$(out zone)" --project "$TF_VAR_project_id"
sed -e "s|@GSA@|$(out reader_gsa)|" -e "s|@BUCKET@|$(out bucket)|" "$LAB/manifests/workload.yaml" | kubectl apply -f -
kubectl -n wi-lab rollout status deploy/reader --timeout=300s

cat <<MSG

Ready. Use the lab's kubeconfig:   export KUBECONFIG=$LAB/.kubeconfig
Symptom:  kubectl -n wi-lab exec deploy/reader -- gcloud storage cat gs://$(out bucket)/hello.txt
fails. Find the first broken link (lesson README, "Troubleshooting"), fix it, and run ./verify.sh.
Finish with ./teardown.sh.
MSG
