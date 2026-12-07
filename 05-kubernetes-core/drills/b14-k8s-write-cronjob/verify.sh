#!/usr/bin/env bash
# Objective pass/fail for b14-k8s-write-cronjob. No self-grading.
#
# Checks the LIVE objects in drill-b14 against the spec in README.md:
#   - CronJob db-backup has the schedule, time zone, concurrency and history
#     settings, and a job template with the retry, deadline and cleanup limits;
#   - a run created from it (kubectl create job --from=cronjob/db-backup)
#     completes and logs "backup ok";
#   - Job reindex is an Indexed job of 6 completions, 2 at a time, with its
#     limits, and has completed with each shard 0-5 logged exactly once.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd python3
NS=drill-b14
kc get namespace $NS >/dev/null 2>&1 || unrunnable "namespace $NS is missing - run ./setup.sh first."

CHECK=$(mktemp)
trap 'rm -f "$CHECK"; kc -n $NS delete job -l drill-b14/verify-run=true --ignore-not-found >/dev/null 2>&1' EXIT
cat >"$CHECK" <<'PY'
import json, sys

def bad(msg):
    print("FAIL: " + msg, file=sys.stderr)
    sys.exit(1)

def eq(obj, path, want, what, default=None):
    cur = obj
    for p in path.split("."):
        cur = cur.get(p) if isinstance(cur, dict) else None
    if cur is None:
        cur = default
    if cur != want:
        bad("%s %s is %s; the spec wants %s." % (what, path, json.dumps(cur), json.dumps(want)))

def qty(v):
    v = str(v)
    for suf, mul in (("Mi", 1), ("Gi", 1024), ("m", 0.001)):
        if v.endswith(suf):
            return float(v[:-len(suf)]) * mul
    return float(v)

def pod_checks(pod, what, cmd_word):
    eq(pod, "restartPolicy", "Never", what)
    cs = pod.get("containers", [])
    if len(cs) != 1:
        bad("%s should have exactly one container." % what)
    c = cs[0]
    if c.get("image") != "busybox:1.37":
        bad("%s image is %s; the spec wants busybox:1.37." % (what, c.get("image")))
    if cmd_word not in " ".join(c.get("command", []) + c.get("args", [])):
        bad("%s doesn't run the command from the spec (no %r in it)." % (what, cmd_word))
    r = c.get("resources") or {}
    req, lim = r.get("requests") or {}, r.get("limits") or {}
    if "cpu" not in req or abs(qty(req["cpu"]) - 0.01) > 1e-9 or "memory" not in req or qty(req["memory"]) != 16 \
            or "memory" not in lim or qty(lim["memory"]) != 32:
        bad("%s resources are %s; the spec wants requests cpu 10m / memory 16Mi and limit memory 32Mi."
            % (what, json.dumps(r)))

o = json.load(sys.stdin)
if sys.argv[1] == "cronjob":
    s = o["spec"]
    w = "CronJob db-backup"
    eq(s, "schedule", "15 2 * * *", w)
    eq(s, "timeZone", "America/Los_Angeles", w)
    eq(s, "concurrencyPolicy", "Forbid", w)
    eq(s, "startingDeadlineSeconds", 300, w)
    eq(s, "successfulJobsHistoryLimit", 3, w)
    eq(s, "failedJobsHistoryLimit", 1, w)
    eq(s, "suspend", False, w, default=False)
    j = s["jobTemplate"]["spec"]
    w = "db-backup's job template"
    eq(j, "backoffLimit", 2, w)
    eq(j, "activeDeadlineSeconds", 600, w)
    eq(j, "ttlSecondsAfterFinished", 86400, w)
    pod_checks(j["template"]["spec"], "db-backup's pod", "backup ok")
else:
    s = o["spec"]
    w = "Job reindex"
    eq(s, "completions", 6, w)
    eq(s, "parallelism", 2, w)
    eq(s, "completionMode", "Indexed", w)
    eq(s, "backoffLimit", 1, w)
    eq(s, "activeDeadlineSeconds", 120, w)
    pod_checks(s["template"]["spec"], "reindex's pod", "JOB_COMPLETION_INDEX")
PY

# --- CronJob ---------------------------------------------------------------
kc -n $NS get cronjob db-backup >/dev/null 2>&1 || fail "there is no CronJob named db-backup in $NS."
kc -n $NS get cronjob db-backup -o json | python3 "$CHECK" cronjob || exit 1
info "CronJob db-backup matches the spec"

RUN="verify-db-backup-$(date +%s)"
kc -n $NS create job "$RUN" --from=cronjob/db-backup >/dev/null 2>&1 || fail "could not start a run with: kubectl create job --from=cronjob/db-backup"
kc -n $NS label job "$RUN" drill-b14/verify-run=true >/dev/null 2>&1
kc -n $NS wait --for=condition=complete "job/$RUN" --timeout=90s >/dev/null 2>&1 \
    || fail "a run of db-backup ($RUN) did not complete within 90s. kubectl -n $NS describe job $RUN"
kc -n $NS logs "job/$RUN" 2>/dev/null | grep -q "backup ok" || fail "the db-backup run completed but never logged 'backup ok'."
info "a manual run of db-backup completed and logged 'backup ok'"

# --- Job -------------------------------------------------------------------
kc -n $NS get job reindex >/dev/null 2>&1 || fail "there is no Job named reindex in $NS."
kc -n $NS get job reindex -o json | python3 "$CHECK" job || exit 1
kc -n $NS wait --for=condition=complete job/reindex --timeout=120s >/dev/null 2>&1 \
    || fail "Job reindex has not completed (kubectl -n $NS describe job reindex)."
SUCC=$(kc -n $NS get job reindex -o jsonpath='{.status.succeeded}')
[ "$SUCC" = "6" ] || fail "Job reindex reports $SUCC succeeded pods; the spec wants 6."
SHARDS=$(kc -n $NS logs -l batch.kubernetes.io/job-name=reindex --tail=-1 2>/dev/null | grep -o 'shard [0-9]* done' | sort | uniq -c | awk '{print $1":"$3}' | tr '\n' ' ')
[ "$SHARDS" = "1:0 1:1 1:2 1:3 1:4 1:5 " ] \
    || fail "reindex's pods should log 'shard N done' once for each N from 0 to 5; got (count:shard) '$SHARDS'."
info "Job reindex completed 6 indexed shards, each exactly once"

pass "db-backup and reindex are written to spec and both run to completion."
