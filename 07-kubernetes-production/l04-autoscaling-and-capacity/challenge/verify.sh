#!/usr/bin/env bash
# l04 verify, in three stages:
#   1. state: priorities, QoS, the batch cap (by dry-run creates), the HPA's bounds;
#   2. disruption: evicts ledger pods through the Eviction API, as a node drain would;
#   3. load: runs a load Job against api for a few minutes, records the replica count
#      every 5 s during the load and for a minute after it, and checks api scaled out,
#      never scaled in under load, and didn't drop straight back when the load stopped.
# Stage 3 only runs when 1 and 2 pass. Takes about 4-5 minutes in all.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m07-l04
LOAD_SECONDS=${L04_LOAD_SECONDS:-150}
HOLD_SECONDS=${L04_HOLD_SECONDS:-60}

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
kc top pods -n kube-system >/dev/null 2>&1 || unrunnable "the metrics API isn't answering (kubectl top). The HPA needs metrics-server."

for spec in ledger:2 batch:4; do
    d=${spec%%:*}; want=${spec##*:}
    n=$(kc -n "$NS" get deploy "$d" -o jsonpath='{.spec.replicas}' 2>/dev/null)
    [ "${n:-0}" = "$want" ] || fail "deployment $d must run $want replicas (spec.replicas is ${n:-missing})."
    kc -n "$NS" rollout status "deploy/$d" --timeout=120s >/dev/null 2>&1 || fail "deployment $d is not fully rolled out and Ready."
done
kc -n "$NS" rollout status deploy/api --timeout=120s >/dev/null 2>&1 || fail "deployment api is not fully rolled out and Ready."

FAILS=()
pods=$(kc -n "$NS" get pods -o json | jq -c '[.items[] | select(.metadata.deletionTimestamp == null and .status.phase == "Running")]')
prio() { jq -r --arg a "$1" '[.[] | select(.metadata.labels.app == $a) | .spec.priority // 0] | unique | join(",")' <<<"$pods"; }
P_LEDGER=$(prio ledger); P_API=$(prio api); P_BATCH=$(prio batch)
for x in "ledger:$P_LEDGER" "api:$P_API" "batch:$P_BATCH"; do
    case "${x#*:}" in *,*) FAILS+=("${x%%:*} pods run at mixed priorities (${x#*:}); let the rollout finish") ;; esac
done
if [[ "$P_LEDGER$P_API$P_BATCH" != *,* ]]; then
    [ "$P_LEDGER" -gt "$P_API" ] || FAILS+=("ledger (priority $P_LEDGER) must outrank api (priority $P_API)")
    [ "$P_API" -gt "$P_BATCH" ]  || FAILS+=("batch (priority $P_BATCH) must rank below api (priority $P_API)")
    [ "$P_BATCH" -lt 0 ]         || FAILS+=("batch must run below the default priority of 0 (it is $P_BATCH), so it is the first to give way")
fi
bp=$(jq -r '[.[] | select(.metadata.labels.app == "batch") | .spec.preemptionPolicy // "PreemptLowerPriority"] | unique | join(",")' <<<"$pods")
[ "$bp" = Never ] || FAILS+=("batch pods may preempt other pods (preemptionPolicy $bp); batch must never evict anyone to get scheduled")
gd=$(kc get priorityclasses -o json | jq -r '.items[] | select(.globalDefault == true and (.metadata.name | startswith("m07-l04-"))) | .metadata.name')
[ -z "$gd" ] || FAILS+=("PriorityClass $gd is globalDefault: that changes every new pod in the cluster. Use priorityClassName instead")
unl=$(kc get priorityclasses -o json | jq -r '.items[] | select(.metadata.name | startswith("m07-l04-")) | select(.metadata.labels.course != "platform-engineering") | .metadata.name')
[ -z "$unl" ] || FAILS+=("PriorityClass(es) missing label course=platform-engineering: $unl")

q=$(jq -r '[.[] | select(.metadata.labels.app == "ledger") | .status.qosClass] | unique | join(",")' <<<"$pods")
[ "$q" = Guaranteed ] || FAILS+=("ledger pods are QoS $q; tier 1 must be Guaranteed")
be=$(jq -r '[.[] | select(.metadata.labels.app == "batch" and .status.qosClass == "BestEffort") | .metadata.name] | join(" ")' <<<"$pods")
[ -z "$be" ] || FAILS+=("batch pods are BestEffort (no requests or limits): $be")

# The batch cap: anything at batch's priority is capped at 1 CPU / 1Gi of limits in total,
# and the cap doesn't touch other workloads.
bclass=$(jq -r '[.[] | select(.metadata.labels.app == "batch") | .spec.priorityClassName // empty][0] // empty' <<<"$pods")
probe() { # <priorityClassName or -> <cpu limit> <memory limit>
    local pc=$1 json
    json=$(jq -n --arg pc "$pc" --arg c "$2" --arg m "$3" '{
        apiVersion: "v1", kind: "Pod", metadata: {name: "verify-cap", labels: {app: "verify"}},
        spec: {containers: [{name: "c", image: "busybox:1.36.1", command: ["true"],
               resources: {requests: {cpu: "10m", memory: "16Mi"}, limits: {cpu: $c, memory: $m}}}]}
      } | if $pc != "-" then .spec.priorityClassName = $pc else . end')
    printf '%s' "$json" | kc -n "$NS" create --dry-run=server -f - -o name 2>&1
}
if [ -z "$bclass" ]; then
    FAILS+=("batch pods have no priorityClassName, so nothing can cap batch by priority")
else
    out=$(probe "$bclass" 1 64Mi) && FAILS+=("a new pod at batch priority asking for a 1-CPU limit was admitted; batch's total must stay within 1 CPU")
    out=$(probe "$bclass" 10m 1Gi) && FAILS+=("a new pod at batch priority asking for a 1Gi memory limit was admitted; batch's total must stay within 1Gi")
    out=$(probe "$bclass" 10m 16Mi) || FAILS+=("a small pod at batch priority was refused ($out): the cap is too tight for batch to run at all")
fi
out=$(probe - 1500m 1536Mi) || FAILS+=("a pod at default priority with a 1.5-CPU limit was refused ($out): the batch cap must not limit other workloads")

hpa=$(kc -n "$NS" get hpa -o json | jq -c '[.items[] | select(.spec.scaleTargetRef.kind == "Deployment" and .spec.scaleTargetRef.name == "api")]')
if [ "$(jq length <<<"$hpa")" -ne 1 ]; then
    FAILS+=("there must be exactly one HorizontalPodAutoscaler targeting deployment api")
else
    mn=$(jq '.[0].spec.minReplicas // 1' <<<"$hpa"); mx=$(jq '.[0].spec.maxReplicas' <<<"$hpa")
    [ "$mn" -ge 2 ] || FAILS+=("api's HPA minReplicas is $mn; keep at least 2 for availability")
    [ "$mx" -le 6 ] || FAILS+=("api's HPA maxReplicas is $mx; the namespace budget allows at most 6")
fi

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} capacity check(s) failed (above); the load test runs once these pass."
fi
info "state checks pass"

# ---- 2. a drain's view of ledger ----------------------------------------------------
evict() {
    kc create --raw "/api/v1/namespaces/$NS/pods/$1/eviction" -f - 2>&1 <<EOF
{"apiVersion":"policy/v1","kind":"Eviction","metadata":{"name":"$1","namespace":"$NS"}}
EOF
}
mapfile -t lp < <(jq -r '.[] | select(.metadata.labels.app == "ledger") | .metadata.name' <<<"$pods")
out=$(evict "${lp[0]}") || fail "evicting one ledger pod (as a node drain would) was refused: $out. One at a time must be allowed, or drains and upgrades hang."
out=$(evict "${lp[1]}") && fail "a second ledger pod was evicted while the first was still being replaced: the budget must keep at least one ledger pod up during voluntary disruptions."
grep -q 'disruption budget' <<<"$out" || info "second eviction refused: $out"
assert_k8s_ready "$NS" ledger 2 "ledger didn't recover from the eviction."
info "ledger: one voluntary eviction allowed, the second refused"

# ---- 3. load ---------------------------------------------------------------------------
kc -n "$NS" delete job verify-load --ignore-not-found >/dev/null 2>&1
cleanup() { kc -n "$NS" delete job verify-load --ignore-not-found --wait=false >/dev/null 2>&1; }
trap cleanup EXIT
cat <<EOF | kc -n "$NS" apply -f - >/dev/null || fail "could not start the load Job (is something in the namespace refusing it?)"
apiVersion: batch/v1
kind: Job
metadata: { name: verify-load }
spec:
  parallelism: 3
  completions: 3
  backoffLimit: 0
  activeDeadlineSeconds: $((LOAD_SECONDS + 30))
  template:
    metadata: { labels: { app: verify-load } }
    spec:
      restartPolicy: Never
      containers:
        - name: load
          image: busybox:1.36.1
          command: ["sh", "-c", "end=\$(( \$(date +%s) + $LOAD_SECONDS )); while [ \$(date +%s) -lt \$end ]; do wget -q -O /dev/null -T 5 http://api/cgi-bin/work || true; done"]
          resources:
            requests: { cpu: 50m, memory: 16Mi }
            limits: { cpu: 300m, memory: 32Mi }
EOF
replicas() { kc -n "$NS" get deploy api -o jsonpath='{.spec.replicas}'; }
info "load running for ${LOAD_SECONDS}s; sampling api replicas every 5s ..."
# Drops count once the HPA has scaled out in this run: a count still settling from an
# earlier run (verify re-run within minutes) is not thrashing.
hist=(); peak=0; prev=$(replicas); dropped=""; rose=0
end=$(( SECONDS + LOAD_SECONDS ))
while [ $SECONDS -lt $end ]; do
    r=$(replicas); hist+=("$r")
    [ "$r" -gt "$peak" ] && peak=$r
    [ "$r" -gt "$prev" ] && rose=1
    [ $rose -eq 1 ] && [ "$r" -lt "$prev" ] && dropped="${dropped:+$dropped, }$prev->$r at +$(( LOAD_SECONDS - (end - SECONDS) ))s"
    prev=$r; sleep 5
done
cleanup
info "replicas under load: ${hist[*]}"
[ "$peak" -ge 3 ] || fail "api never scaled past $peak replicas under load. Look at: kubectl -n $NS describe hpa (the TARGETS column, conditions and events)."
[ -z "$dropped" ] || fail "api scaled in while the load was still running ($dropped): the autoscaler is thrashing."
[ "$peak" -le 6 ] || fail "api reached $peak replicas; the maximum is 6."

info "load stopped; watching for ${HOLD_SECONDS}s ..."
after=(); end=$(( SECONDS + HOLD_SECONDS ))
while [ $SECONDS -lt $end ]; do
    r=$(replicas); after+=("$r")
    [ "$r" -lt "$prev" ] && fail "api dropped from $prev to $r replicas within ${HOLD_SECONDS}s of the load stopping (samples: ${after[*]}). A short lull isn't the end of the peak: scale-in must wait."
    prev=$r; sleep 5
done
info "replicas after load: ${after[*]}"

pass "ledger is protected, batch is capped below everyone, and api scaled ${hist[0]}->$peak under load without thrashing"
