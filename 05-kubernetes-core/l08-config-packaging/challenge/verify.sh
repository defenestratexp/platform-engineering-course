#!/usr/bin/env bash
# l08 verify: `helm upgrade` of chart/greeter with new values takes effect: the replica
# count and greeting are applied, a config change replaces every pod, every pod serves
# the new greeting, and the API token reaches the pods from a Secret, not a ConfigMap.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3 (https://helm.sh/docs/intro/install/)."
require_cmd jq
require_cmd base64
NS=m05-l08
REL=greeter
CHART="$DRILL_DIR/chart/greeter"
hc() { helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" "$@"; }

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
hc status "$REL" >/dev/null 2>&1 || unrunnable "release $REL is not installed in $NS. Run ./teardown.sh && ./setup.sh."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
RUN="$RANDOM$RANDOM"
TOKEN="tok-$RUN-$(date +%s)"
G1="Welcome to run $RUN"
G2="Goodbye from run $RUN"

upgrade() {   # upgrade <greeting>
    hc upgrade "$REL" "$CHART" --set-string greeting="$1" --set-string apiToken="$TOKEN" \
        --set replicaCount=3 --wait --timeout 180s >"$TMP/up.out" 2>&1 \
        || fail "helm upgrade failed: $(tail -3 "$TMP/up.out")"
}
pods() {      # names of the running, non-terminating greeter pods
    kc -n "$NS" get pods -l app.kubernetes.io/instance="$REL" -o json \
        | jq -r '.items[] | select(.metadata.deletionTimestamp == null and .status.phase == "Running") | .metadata.name' | sort
}
page() { kc get --raw "/api/v1/namespaces/$NS/pods/http:$1:8080/proxy/" 2>/dev/null; }
all_serve() { # all_serve <text>: every pod answers with the text
    local p n=0
    for p in $(pods); do page "$p" | grep -qF "$1" || return 1; n=$((n + 1)); done
    [ "$n" -ge 3 ]
}

# ---------------------------------------------------------------- upgrade 1 ---
info "helm upgrade: replicaCount=3, a new greeting and a new token"
upgrade "$G1"
kc -n "$NS" get deploy "$REL" >/dev/null 2>&1 || fail "the chart no longer creates Deployment $REL."
kc -n "$NS" rollout status deploy/"$REL" --timeout=120s >/dev/null 2>&1 || fail "Deployment $REL did not finish rolling out."
ready=$(k8s_ready_replicas "$NS" "$REL")
[ "$ready" = 3 ] || fail "after upgrading with replicaCount=3, Deployment $REL has $ready ready replicas."
wait_for 30 all_serve "$G1" || fail "after upgrading with greeting='$G1', not every pod serves it. One pod returned: $(page "$(pods | head -1)" | tr -d '\n' | head -c 200)"
pods >"$TMP/pods1"
info "3 replicas, all serving the new greeting"

# -------------------------------------------------------------- the token ---
for p in $(cat "$TMP/pods1"); do
    got=$(kc -n "$NS" exec "$p" -c web -- printenv API_TOKEN 2>/dev/null)
    [ "$got" = "$TOKEN" ] || fail "pod $p does not have the current token in API_TOKEN (got '${got:-nothing}')."
done
leak=$(kc -n "$NS" get configmaps -o json \
    | jq -r --arg t "$TOKEN" '.items[] | select([.data // {} | .[] | contains($t)] | any) | .metadata.name')
[ -z "$leak" ] || fail "the API token is readable in ConfigMap(s): $leak. Anyone who can read ConfigMaps can read it."
found=$(kc -n "$NS" get secrets -o json | jq -r --arg t "$TOKEN" '
    .items[] | select(.type != "helm.sh/release.v1")
    | select([.data // {} | .[] | @base64d | contains($t)] | any) | .metadata.name')
[ -n "$found" ] || fail "no Secret in $NS holds the API token, but the pods have it. Where does it come from?"
info "API_TOKEN comes from Secret $found; no ConfigMap holds it"

# ---------------------------------------------------------------- upgrade 2 ---
info "helm upgrade: only the greeting changes"
upgrade "$G2"
kc -n "$NS" rollout status deploy/"$REL" --timeout=120s >/dev/null 2>&1 || fail "Deployment $REL did not finish rolling out after the second upgrade."
pods >"$TMP/pods2"
same=$(comm -12 "$TMP/pods1" "$TMP/pods2")
[ -z "$same" ] || fail "a helm upgrade that only changed the greeting did not replace the pods ($(echo $same) still running). A config change must roll the Deployment."
wait_for 30 all_serve "$G2" || fail "after upgrading with greeting='$G2', not every pod serves it."
st=$(hc status "$REL" -o json | jq -r '.info.status')
[ "$st" = deployed ] || fail "release $REL is in state '$st', not deployed."

pass "helm upgrade applies replicas and greeting, rolls the pods on config change, and the token comes from a Secret"
