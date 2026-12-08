#!/usr/bin/env bash
# l02 verify: checks every app the gauntlet deployed (work/state.json) against its
# definition of healthy in README.md. Healthy means the app works AND the guardrail around
# it is still in place: a NetworkPolicy still restricts, the quota still exists, the PDB
# still protects, the taint is still on the node. Deleting the guardrail is not a fix.
# On PASS it appends the run's seed, fault count and elapsed time to MY-NOTES.md.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd python3

STATE="$DRILL_DIR/work/state.json"
[ -f "$STATE" ] || fail "work/state.json is missing. Run ./setup.sh first."
read -r SEED NFAULTS STARTED APPS < <(python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(s["seed"], s["faults"], s["started"], " ".join(s["apps"]))' "$STATE")

PROBLEMS=()
bad() { PROBLEMS+=("$1"); }

deploy_done() {  # deploy_done <ns> <deploy>: the current spec is fully rolled out and every replica ready
    local f
    f=$(kc -n "$1" get deploy "$2" -o jsonpath='{.metadata.generation} {.status.observedGeneration} {.spec.replicas} {.status.updatedReplicas} {.status.readyReplicas} {.status.availableReplicas} {.status.replicas}') || return 1
    set -- $f
    [ $# -eq 7 ] && [ "$1" = "$2" ] && [ "$3" = "$4" ] && [ "$3" = "$5" ] && [ "$3" = "$6" ] && [ "$3" = "$7" ]
}
rolled_out() {   # rolled_out <app> <deploy>: every replica updated and ready
    local ns=m17-$1 d=$2
    kc -n "$ns" get deploy "$d" >/dev/null 2>&1 || { bad "$1: deployment $d is missing (fix it, don't delete it)"; return 1; }
    wait_for 3 deploy_done "$ns" "$d" \
        || { bad "$1: deployment $d is not fully rolled out and ready"; return 1; }
}
can_fetch() {    # can_fetch <app> <deploy> <url>: wget from inside the deployment's pod
    kc -n "m17-$1" exec deploy/"$2" -- wget -q -T 3 -O /dev/null "$3" >/dev/null 2>&1
}
restarts() {
    kc -n "m17-$1" get pods -l app="$2" -o jsonpath='{range .items[*]}{range .status.containerStatuses[*]}{.restartCount}{"\n"}{end}{end}' \
        | awk '{s+=$1} END {print s+0}'
}
sa_can() { kc auth can-i "$@" --as=system:serviceaccount:m17-reporter:reporter >/dev/null 2>&1; }

check_relay() {
    rolled_out relay relay || return
    rolled_out relay origin || return
    rolled_out relay vault || return
    can_fetch relay relay http://origin:8080/ || { bad "relay: cannot fetch from origin"; return; }
    can_fetch relay relay http://vault:8080/ && bad "relay: can reach vault; relay's egress must stay limited to origin (and what it needs to find it)"
}
check_ledger() {
    rolled_out ledger ledger-api || return
    rolled_out ledger ledger-client || return
    rolled_out ledger intruder || return
    can_fetch ledger intruder http://ledger-api:8080/ && bad "ledger: intruder can reach ledger-api; only ledger-client may"
}
check_reporter() {
    rolled_out reporter reporter || return
    sa_can list configmaps -n m17-reporter || { bad "reporter: its ServiceAccount cannot list ConfigMaps"; return; }
    if sa_can get secrets -n m17-reporter || sa_can list configmaps -n default || sa_can create pods -n m17-reporter || sa_can '*' '*' -n m17-reporter; then
        bad "reporter: its ServiceAccount has more access than reading ConfigMaps in its own namespace"
    fi
}
check_billing() {
    rolled_out billing billing || return
    lp=$(kc -n m17-billing get deploy billing -o jsonpath='{.spec.template.spec.containers[0].livenessProbe}')
    [ -n "$lp" ] || { bad "billing: the liveness probe is gone; it must stay, and pass"; return; }
    r1=$(restarts billing billing); sleep 15; r2=$(restarts billing billing)
    [ "$r1" = "$r2" ] || bad "billing: containers are still being restarted"
}
check_thumbnailer() {
    rolled_out thumbnailer thumbnailer || return
    lim=$(kc -n m17-thumbnailer get deploy thumbnailer -o jsonpath='{.spec.template.spec.containers[0].resources.limits.memory}')
    [ -n "$lim" ] || bad "thumbnailer: it must keep a memory limit"
}
check_gateway() { rolled_out gateway gateway; }
check_archive() {
    rolled_out archive archive || return
    claim=$(kc -n m17-archive get deploy archive -o jsonpath='{.spec.template.spec.volumes[?(@.name=="data")].persistentVolumeClaim.claimName}')
    [ -n "$claim" ] || { bad "archive: /data must be a PersistentVolumeClaim, not scratch space"; return; }
    phase=$(kc -n m17-archive get pvc "$claim" -o jsonpath='{.status.phase}' 2>/dev/null)
    [ "$phase" = Bound ] || bad "archive: claim $claim is not Bound"
}
check_search() {
    rolled_out search search-api || return
    rolled_out search search-ui || return
    eps=$(kc -n m17-search get endpointslices -l kubernetes.io/service-name=search-api -o jsonpath='{.items[*].endpoints[*].addresses[*]}')
    [ -n "$eps" ] || bad "search: Service search-api has no endpoints"
}
check_pricing() {
    rolled_out pricing pricing || return
    v=$(kc -n m17-pricing exec deploy/pricing -- printenv PRICE_TABLE 2>/dev/null)
    [ "$v" = v2-standard ] || bad "pricing: PRICE_TABLE in the container is '$v', not the price table from pricing-config"
}
check_session() {
    rolled_out session session || return
    out=$(kc -n m17-session get pdb -o json | python3 -c '
import json, sys
best = "none"
for p in json.load(sys.stdin)["items"]:
    sel = p["spec"].get("selector") or {}
    if (sel.get("matchLabels") or {}).get("app") != "session" and not sel.get("matchExpressions"):
        continue
    st = p.get("status", {})
    exp, allowed, healthy = st.get("expectedPods", 0), st.get("disruptionsAllowed", 0), st.get("currentHealthy", 0)
    if exp >= 2 and allowed >= 1 and healthy - allowed >= 1:
        best = "ok"; break
    name = p["metadata"]["name"]
    best = f"{name}: expects {exp}, healthy {healthy}, allows {allowed} disruption(s)"
print(best)')
    case $out in
        ok) ;;
        none) bad "session: no PodDisruptionBudget protects the session Pods; it must keep protecting them" ;;
        *) bad "session: the PodDisruptionBudget must allow a drain to evict one Pod while keeping at least one up ($out)" ;;
    esac
}
check_batch() {
    rolled_out batch batch || return
    node=$(kc -n m17-batch get pods -l app=batch -o jsonpath='{.items[0].spec.nodeName}')
    [ -n "$node" ] || { bad "batch: no Pod is running"; return; }
    pool=$(kc get node "$node" -o jsonpath='{.metadata.labels.m17-gauntlet/pool}')
    [ "$pool" = batch ] || { bad "batch: it must run on the batch pool (nodes labelled m17-gauntlet/pool=batch)"; return; }
    kc get node "$node" -o jsonpath='{range .spec.taints[*]}{.key}={.value}:{.effect}{"\n"}{end}' | grep -qx 'm17-gauntlet/pool=batch:NoSchedule' \
        || bad "batch: the batch pool's taint is gone; the pool must stay reserved"
}
check_analytics() {
    rolled_out analytics analytics || return
    req=$(kc -n m17-analytics get deploy analytics -o jsonpath='{.spec.template.spec.containers[0].resources.requests.memory}')
    [ -n "$req" ] || bad "analytics: it must keep a memory request"
}
check_orders() {
    rolled_out orders orders || return
    rq=$(kc -n m17-orders get resourcequota -o jsonpath='{range .items[*]}{.spec.hard}{"\n"}{end}')
    echo "$rq" | grep -q 'limits.memory' && echo "$rq" | grep -q 'requests.cpu' \
        || bad "orders: the namespace's ResourceQuota (requests.cpu, limits.memory) must stay"
}

info "seed $SEED, $NFAULTS fault(s): checking $APPS"
for app in $APPS; do
    if ! kc get namespace "m17-$app" >/dev/null 2>&1; then
        bad "$app: namespace m17-$app is gone. Run ./teardown.sh && ./setup.sh --seed $SEED to start again"
        continue
    fi
    n=${#PROBLEMS[@]}
    "check_$app"
    [ ${#PROBLEMS[@]} -eq "$n" ] && info "$app: healthy"
done

elapsed=$(( $(date +%s) - STARTED ))
mmss=$(printf '%d:%02d' $((elapsed / 60)) $((elapsed % 60)))
if [ ${#PROBLEMS[@]} -gt 0 ]; then
    for p in "${PROBLEMS[@]}"; do printf '  - %s\n' "$p" >&2; done
    fail "${#PROBLEMS[@]} problem(s) left. Elapsed so far: $mmss."
fi
printf -- '- %s: seed %s, %s fault(s), %s\n' "$(date +%F)" "$SEED" "$NFAULTS" "$mmss" >> "$DRILL_DIR/MY-NOTES.md"
pass "all $NFAULTS app(s) healthy with their guardrails intact, in $mmss (recorded in MY-NOTES.md)."
