#!/usr/bin/env bash
# l01 verify: runs the deploy pipeline's own command (helm upgrade with deploy/values-1.1.yaml)
# and checks the result from the outside: the upgrade succeeds, the release history from
# before the incident is still there, three pods are Ready and every one serves ledger 1.1.
# It doesn't care how you un-stuck the release.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
require_cmd jq
NS=m23-l01
REL=ledger
hc() { helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" "$@"; }

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
hc history "$REL" >/dev/null 2>&1 || fail "release $REL has no history in $NS. Was it uninstalled? The ticket says keep the history: ./teardown.sh && ./setup.sh to start again."

# ---- the history from before the incident must survive ------------------------------
hist=$(hc history "$REL" --max 1000 -o json 2>/dev/null)
r1=$(jq -r '.[] | select(.revision == 1) | .status' <<<"$hist")
r2=$(jq -r '.[] | select(.revision == 2) | .status' <<<"$hist")
case "$r1" in deployed|superseded) r1ok=yes ;; *) r1ok=no ;; esac
[ "$r1ok" = yes ] && [ "$r2" = failed ] \
    || fail "revisions 1 (the 1.0 install) and 2 (the failed upgrade) are not in the history as they were (got '${r1:-missing}' and '${r2:-missing}'). Uninstalling or reinstalling loses the audit trail the ticket asks you to keep. ./teardown.sh && ./setup.sh to start again."

# ---- the pipeline's command must now work, as written ---------------------------------
info "running the pipeline: helm upgrade $REL ./chart/ledger -f deploy/values-1.1.yaml --wait --timeout 120s"
OUT=$(cd "$DRILL_DIR" && hc upgrade "$REL" ./chart/ledger -f deploy/values-1.1.yaml --wait --timeout 120s 2>&1) \
    || fail "the pipeline's helm upgrade failed: $(tail -2 <<<"$OUT")"
status=$(hc status "$REL" -o json | jq -r .info.status)
[ "$status" = deployed ] || fail "after the pipeline's upgrade the release status is '$status', not deployed."

# ---- what is running --------------------------------------------------------------------
want=3
spec=$(kc -n "$NS" get deploy "$REL" -o jsonpath='{.spec.replicas}' 2>/dev/null)
[ "$spec" = "$want" ] || fail "Deployment $REL asks for ${spec:-no} replicas after the pipeline's upgrade; production runs $want. Where did the 3 come from on day one, and where does it come from now?"
kc -n "$NS" rollout status deploy/"$REL" --timeout=90s >/dev/null 2>&1 \
    || fail "Deployment $REL did not finish rolling out."
ready=$(k8s_ready_replicas "$NS" "$REL")
[ "$ready" = "$want" ] || fail "Deployment $REL has $ready Ready replicas, want $want."

pods=$(kc -n "$NS" get pods -l app.kubernetes.io/instance="$REL" -o json \
    | jq -r '.items[] | select(.metadata.deletionTimestamp == null and .status.phase == "Running") | .metadata.name')
n=0
for p in $pods; do
    body=$(kc get --raw "/api/v1/namespaces/$NS/pods/http:$p:8080/proxy/" 2>/dev/null)
    grep -q "ledger 1.1" <<<"$body" || fail "pod $p serves '$(tr -d '\n' <<<"$body" | head -c 80)', not ledger 1.1."
    n=$((n + 1))
done
[ "$n" -ge "$want" ] || fail "only $n running ledger pods found."

pass "the pipeline's upgrade succeeds, history is intact, and $want Ready pods serve ledger 1.1"
