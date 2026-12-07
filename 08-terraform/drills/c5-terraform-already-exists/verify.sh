#!/usr/bin/env bash
# Objective pass/fail for c5-terraform-already-exists. No self-grading.
#
# Asserts the SYMPTOM is gone: Terraform manages the payments network and the
# data volume, and the plan is clean. Any way of adopting the network passes
# (an import block, or terraform import).
#
# The network must be THE SAME network setup made, with the ledger container
# still attached. Deleting it and letting Terraform create a new one "works" in
# the sense that apply succeeds - it is also an outage for everything on it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_docker
[ -d "$DRILL_DIR/.terraform" ] && [ -f "$DRILL_DIR/.setup-network-id" ] || unrunnable "not initialised - run ./setup.sh first."
tf() { terraform -chdir="$DRILL_DIR" "$@" -no-color; }
trap 'rm -f "$DRILL_DIR"/.verify.*' EXIT

want=$(cat "$DRILL_DIR/.setup-network-id")
have=$(docker network inspect -f '{{.Id}}' drill-c5-payments 2>/dev/null)
[ -n "$have" ] || fail "the drill-c5-payments network is gone. It carries live traffic."
[ "$have" = "$want" ] || fail "drill-c5-payments is a NEW network (ID changed). Everything on the old one was cut off; adopt it, don't replace it."
docker network inspect -f '{{range $k, $v := .Containers}}{{$v.Name}} {{end}}' drill-c5-payments | grep -qw drill-c5-ledger \
    || fail "the ledger container is no longer attached to drill-c5-payments."

tf state list >"$DRILL_DIR/.verify.state" 2>&1 || fail "terraform state list errors."
grep -qx 'docker_network.payments' "$DRILL_DIR/.verify.state" || fail "docker_network.payments is not in the state. Terraform does not manage the network yet."
grep -qx 'docker_volume.payments_data' "$DRILL_DIR/.verify.state" || fail "docker_volume.payments_data is not in the state. The new volume has not been applied."

tf plan -input=false -lock=false -detailed-exitcode >"$DRILL_DIR/.verify.log" 2>&1
case $? in
    0) ;;
    2) fail "the plan is not clean: $(grep -E 'must be replaced|will be (created|updated|destroyed)|Plan:' "$DRILL_DIR/.verify.log" | head -n3 | tr -s ' ' | tr '\n' ';')" ;;
    *) fail "terraform plan errors: $(grep -m1 'Error:' "$DRILL_DIR/.verify.log" | sed 's/^[│ ]*//')" ;;
esac
pass "Terraform manages the live payments network (same ID, ledger still attached) and the plan is clean."
