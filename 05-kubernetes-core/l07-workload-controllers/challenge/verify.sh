#!/usr/bin/env bash
# l07 verify: applies and runs the manifests in work/ and checks how they behave.
#   shards.yaml  Indexed Job: runs clean, stops at once on exit 42, retries other
#                failures per shard without stopping the other shards.
#   report.yaml  CronJob: the agreed schedule and limits, and a manual run succeeds.
#   web.yaml     Deployment + PDB: a rollout never drops below 4 available or above 5
#                pods; a drain may evict exactly one pod at a time.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m05-l07
WORK="$DRILL_DIR/work"

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
for f in shards.yaml report.yaml web.yaml; do
    [ -s "$WORK/$f" ] || fail "work/$f is missing or empty."
done

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
RUNID=$(( RANDOM % 9000 + 1000 ))

# ------------------------------------------------------------- shard job ---
set_plan() {   # set_plan [index=code ...]
    local args=(--from-file=run.sh="$DRILL_DIR/kit/run.sh") kv
    for kv in "$@"; do args+=(--from-literal="fail-${kv%%=*}=${kv#*=}"); done
    kc -n "$NS" create configmap shard-kit "${args[@]}" --dry-run=client -o yaml \
        | kc apply -f - >/dev/null 2>&1 || unrunnable "could not update ConfigMap shard-kit."
    sleep 2
}
# Render the learner's Job, rename it, create it.
start_run() {
    local name=$1
    kc -n "$NS" create -f "$WORK/shards.yaml" --dry-run=client -o json >"$TMP/job.json" 2>"$TMP/job.err" \
        || fail "work/shards.yaml does not parse: $(head -2 "$TMP/job.err")"
    jq -e 'if type == "object" and .kind == "List" then (.items | length == 1 and .[0].kind == "Job") else .kind == "Job" end' \
        "$TMP/job.json" >/dev/null || fail "work/shards.yaml must hold exactly one Job."
    jq --arg n "$name" 'if .kind == "List" then .items[0] else . end | .metadata.name = $n | .metadata.namespace = "'"$NS"'"' \
        "$TMP/job.json" >"$TMP/$name.json"
    kc create -f "$TMP/$name.json" >/dev/null 2>"$TMP/create.err" \
        || fail "the API server refused the Job in work/shards.yaml: $(head -3 "$TMP/create.err")"
}
job_done() {   # true once the Job has a Complete or Failed condition
    kc -n "$NS" get job "$1" -o json 2>/dev/null \
        | jq -e '[.status.conditions[]? | select((.type == "Complete" or .type == "Failed") and .status == "True")] | length > 0' >/dev/null
}
job_state() { kc -n "$NS" get job "$1" -o json | jq -r '
    ([.status.conditions[]? | select((.type == "Complete" or .type == "Failed") and .status == "True")][0]) as $c
    | "\($c.type // "Running") \($c.reason // "-") completed=\(.status.completedIndexes // "") failed=\(.status.failedIndexes // "")"'; }
pods_for_index() {
    kc -n "$NS" get pods -l "batch.kubernetes.io/job-name=$1,batch.kubernetes.io/job-completion-index=$2" -o name 2>/dev/null | wc -l
}

info "shards: clean run"
set_plan
start_run "shards-ok-$RUNID"
J="shards-ok-$RUNID"
spec=$(kc -n "$NS" get job "$J" -o json)
[ "$(jq -r '.spec.completionMode' <<<"$spec")" = Indexed ] || fail "the shard Job is not an Indexed Job; each pod needs its shard number."
[ "$(jq -r '.spec.completions' <<<"$spec")" = 6 ] || fail "the shard Job must complete 6 shards (spec.completions is $(jq -r '.spec.completions' <<<"$spec"))."
[ "$(jq -r '.spec.parallelism' <<<"$spec")" = 3 ] || fail "the shard Job must run 3 shards at a time (spec.parallelism is $(jq -r '.spec.parallelism' <<<"$spec"))."
ttl=$(jq -r '.spec.ttlSecondsAfterFinished // "none"' <<<"$spec")
[ "$ttl" = 600 ] || fail "finished shard Jobs must be cleaned up 10 minutes after they finish (ttlSecondsAfterFinished is $ttl)."
ad=$(jq -r '.spec.activeDeadlineSeconds // "none"' <<<"$spec")
[ "$ad" = 300 ] || fail "a shard Job must give up after 5 minutes in total (activeDeadlineSeconds is $ad)."
wait_for 120 job_done "$J" || fail "the clean shard run did not finish within 2 minutes: $(job_state "$J")"
st=$(job_state "$J")
[[ "$st" == "Complete "*"completed=0-5 "* ]] || fail "the clean shard run should complete shards 0-5; it ended: $st"
for i in 0 1 2 3 4 5; do
    kc -n "$NS" logs -l "batch.kubernetes.io/job-name=$J,batch.kubernetes.io/job-completion-index=$i" --tail=5 2>/dev/null \
        | grep -q "shard $i: ok" || fail "shard $i's pod did not run the worker (expected 'shard $i: ok' in its log). Pods must run /kit/run.sh from ConfigMap shard-kit."
done
info "  completed 0-5"

info "shards: shard 4 has corrupt input (exit 42)"
set_plan 4=42
J="shards-poison-$RUNID"
start_run "$J"
wait_for 90 job_done "$J" || fail "with corrupt input in shard 4 the Job should fail at once; after 90 s it is: $(job_state "$J")"
st=$(job_state "$J")
[[ "$st" == "Failed PodFailurePolicy "* ]] \
    || fail "exit code 42 means retrying can't help: the whole Job should fail at once because of a pod failure policy. It ended: $st"
n=$(pods_for_index "$J" 4)
[ "$n" -eq 1 ] || fail "shard 4 (exit 42) ran $n times; it must not be retried."
info "  failed at once by pod failure policy, shard 4 ran once"

info "shards: shard 1 keeps failing with a temporary error (exit 1)"
set_plan 1=1
J="shards-flaky-$RUNID"
start_run "$J"
wait_for 180 job_done "$J" || fail "with shard 1 always failing, the Job should end within 3 minutes; it is: $(job_state "$J")"
st=$(job_state "$J")
[[ "$st" == "Failed "*" completed=0,2-5 failed=1" ]] \
    || fail "with shard 1 always failing, expected the Job to end Failed with shards 0,2-5 completed and shard 1 reported as the failed shard (each shard has its own retry budget). It ended: $st"
n=$(pods_for_index "$J" 1)
[ "$n" -eq 3 ] || fail "shard 1 ran $n times; it should run once and be retried 2 more times (3 in total)."
info "  other shards completed, shard 1 tried 3 times"
set_plan

# --------------------------------------------------------------- cronjob ---
info "report: CronJob settings and a manual run"
kc -n "$NS" apply -f "$WORK/report.yaml" >/dev/null 2>"$TMP/cj.err" || fail "applying work/report.yaml failed: $(head -3 "$TMP/cj.err")"
cj=$(kc -n "$NS" get cronjob report -o json 2>/dev/null) || fail "work/report.yaml did not create CronJob report in $NS."
chk() {  # chk <jq path> <want> <what>
    local got; got=$(jq -r "$1 // \"unset\"" <<<"$cj")
    [ "$got" = "$2" ] || fail "CronJob report: $3 ($1 is $got, wanted $2)."
}
chk .spec.schedule "30 6 * * 1-5" "runs at 06:30 Monday to Friday"
chk .spec.timeZone "America/Chicago" "in Chicago time"
chk .spec.concurrencyPolicy Forbid "a run must never start while the previous one is still going"
chk .spec.startingDeadlineSeconds 600 "a run more than 10 minutes late is skipped"
chk .spec.successfulJobsHistoryLimit 2 "keeps the last 2 successful runs"
chk .spec.failedJobsHistoryLimit 2 "keeps the last 2 failed runs"
chk .spec.jobTemplate.spec.backoffLimit 1 "retries a failed run once"
chk .spec.jobTemplate.spec.activeDeadlineSeconds 900 "a run is stopped after 15 minutes"
[ "$(jq -r '.spec.suspend // false' <<<"$cj")" = false ] || fail "CronJob report is suspended."
M="report-verify-$RUNID"
kc -n "$NS" create job "$M" --from=cronjob/report >/dev/null || fail "could not start a run from CronJob report."
job_ok() { [ "$(kc -n "$NS" get job "$M" -o jsonpath='{.status.succeeded}' 2>/dev/null)" = 1 ]; }
wait_for 90 job_ok || fail "a manual run of report did not succeed within 90 s: $(job_state "$M")"
kc -n "$NS" logs "job/$M" 2>/dev/null | grep -q "report generated" || fail "a run of report should print 'report generated'."
info "  settings match, manual run succeeded"

# ---------------------------------------------------------- deployment ---
info "web: rollout capacity"
kc -n "$NS" apply -f "$WORK/web.yaml" >/dev/null 2>"$TMP/web.err" || fail "applying work/web.yaml failed: $(head -3 "$TMP/web.err")"
kc -n "$NS" get deploy web >/dev/null 2>&1 || fail "work/web.yaml did not create Deployment web."
kc -n "$NS" rollout status deploy/web --timeout=180s >/dev/null 2>&1 || fail "Deployment web did not finish rolling out within 3 minutes."
d=$(kc -n "$NS" get deploy web -o json)
[ "$(jq -r '.spec.replicas' <<<"$d")" = 4 ] || fail "Deployment web must run 4 replicas."
[ "$(jq -r '.spec.minReadySeconds // 0' <<<"$d")" -ge 5 ] || fail "a web pod should count as available only after it has been Ready for 5 s."
[ "$(jq -r '.spec.revisionHistoryLimit' <<<"$d")" = 3 ] || fail "Deployment web should keep 3 old revisions for rollback."
# The pods must actually serve.
body() { kc get --raw "/api/v1/namespaces/$NS/pods/http:$1:8080/proxy/" 2>/dev/null; }
p=$(kc -n "$NS" get pods -l app.kubernetes.io/name=web -o jsonpath='{.items[0].metadata.name}')
[ -n "$p" ] || fail "no pods labelled app.kubernetes.io/name=web."
body "$p" | grep -qi nginx || fail "pod $p does not answer HTTP on port 8080."

kc -n "$NS" patch deploy web --type merge \
    -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"verify/rollout\":\"$RUNID\"}}}}}" >/dev/null \
    || unrunnable "could not start a rollout."
gen=$(kc -n "$NS" get deploy web -o jsonpath='{.metadata.generation}')
min_avail=99; max_pods=0; done_at=0
deadline=$(( SECONDS + 240 ))
while [ $SECONDS -lt $deadline ]; do
    s=$(kc -n "$NS" get deploy web -o json | jq -r '[.status.observedGeneration, (.status.availableReplicas // 0), (.status.replicas // 0), (.status.updatedReplicas // 0)] | @tsv')
    read -r og av rp up <<<"$s"
    [ "$av" -lt "$min_avail" ] && min_avail=$av
    total=$(kc -n "$NS" get pods -l app.kubernetes.io/name=web -o json \
        | jq '[.items[] | select(.metadata.deletionTimestamp == null)] | length')
    [ "$total" -gt "$max_pods" ] && max_pods=$total
    if [ "$og" -ge "$gen" ] && [ "$up" = 4 ] && [ "$rp" = 4 ] && [ "$av" = 4 ]; then done_at=$SECONDS; break; fi
    sleep 0.3
done
[ "$done_at" -gt 0 ] || fail "the rollout of web did not finish within 4 minutes."
[ "$min_avail" -ge 4 ] || fail "during the rollout only $min_avail web pods were available; it must keep all 4."
[ "$max_pods" -le 5 ] || fail "during the rollout $max_pods web pods existed at once; at most one extra is allowed."
info "  rollout kept $min_avail+ available, at most $max_pods pods"

info "web: disruption budget"
pdb_json() { kc -n "$NS" get pdb -o json | jq '[.items[] | select(.status.expectedPods == 4)]'; }
pdb_ready() { [ "$(pdb_json | jq '[.[] | select(.status.currentHealthy == 4)] | length')" -ge 1 ]; }
wait_for 60 pdb_ready || fail "no PodDisruptionBudget in $NS covers the 4 web pods."
allowed=$(pdb_json | jq '[.[] | .status.disruptionsAllowed] | min')
[ "$allowed" -ge 1 ] || fail "the budget allows $allowed disruptions: a node drain would hang forever."
[ "$allowed" -le 1 ] || fail "the budget allows $allowed web pods to be evicted at once; the contract is one at a time."
p=$(kc -n "$NS" get pods -l app.kubernetes.io/name=web -o jsonpath='{.items[0].metadata.name}')
printf '{"apiVersion":"policy/v1","kind":"Eviction","metadata":{"name":"%s","namespace":"%s"}}' "$p" "$NS" >"$TMP/evict.json"
kc create --raw "/api/v1/namespaces/$NS/pods/$p/eviction?dryRun=All" -f "$TMP/evict.json" >/dev/null 2>"$TMP/evict.err" \
    || fail "a dry-run eviction of $p was refused: $(head -2 "$TMP/evict.err")"
info "  disruptionsAllowed is 1 and a dry-run eviction is accepted"

pass "shard Job, CronJob, rollout and disruption budget all behave as contracted"
