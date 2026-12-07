#!/usr/bin/env bash
# m09 l02 ☁ GKE lab teardown: terraform destroy, then check that nothing
# labelled course=platform-engineering is left in the project.
# ☁ untested: validate only.
set -uo pipefail
LAB="$(cd "$(dirname "$0")" && pwd)"
. "$LAB/../../../../../lib/drill.sh"
require_cmd terraform
require_cmd gcloud
[ -n "${TF_VAR_project_id:-}" ] || unrunnable "set TF_VAR_project_id to the project the lab was built in."
P=$TF_VAR_project_id

terraform -chdir="$LAB/infra" destroy -input=false -auto-approve || fail "terraform destroy failed; re-run ./teardown.sh."
rm -f "$LAB/.kubeconfig"

left=""
c=$(gcloud container clusters list --project "$P" --filter='resourceLabels.course=platform-engineering' --format='value(name)' 2>/dev/null)
[ -z "$c" ] || left+=" clusters: $c;"
b=$(gcloud storage buckets list --project "$P" --filter='labels.course=platform-engineering' --format='value(name)' 2>/dev/null)
[ -z "$b" ] || left+=" buckets: $b;"
d=$(gcloud compute disks list --project "$P" --filter='labels.course=platform-engineering' --format='value(name)' 2>/dev/null)
[ -z "$d" ] || left+=" disks: $d;"
s=$(gcloud iam service-accounts list --project "$P" --filter='email~^wi-lab-' --format='value(email)' 2>/dev/null)
[ -z "$s" ] || left+=" service accounts: $s;"
[ -z "$left" ] || fail "still present, delete by hand:$left"
pass "nothing labelled course=platform-engineering is left in $P"
