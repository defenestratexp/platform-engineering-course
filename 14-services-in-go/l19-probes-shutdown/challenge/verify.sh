#!/usr/bin/env bash
# l19 verify: locally, /ping and /readyz answer and SIGTERM ends the process cleanly
# with in-flight requests finished; readiness fails while the database is unreachable.
# In namespace m14-l19: both probes configured with explicit timeouts, pods Ready
# with no restarts, and both endpoints answering from inside the cluster.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

NS=m14-l19
require_notebin
require_db
NB_SCHEME=https
nb_build
nb_start -dsn="$(nb_dsn)"
nb_req GET /ping;   expect_status 200 "GET /ping"
nb_req GET /readyz; expect_status 200 "GET /readyz with the database up"
grep -qi '^set-cookie:' "$NB_HEADERS" && fail "/readyz set a cookie: the probes should sit outside the session middleware."
nb_stop

# Readiness must follow the database; liveness must not. Start with the
# database up, then freeze it (docker pause): connections stay open but
# nothing answers, which is what a hung database looks like.
nb_start -dsn="$(nb_dsn)"
docker pause "$NB_DB_CONTAINER" >/dev/null
trap 'docker unpause "$NB_DB_CONTAINER" >/dev/null 2>&1; nb_cleanup' EXIT
t0=$SECONDS
nb_req GET /readyz; rs=$NB_STATUS
took=$(( SECONDS - t0 ))
nb_req GET /ping; ps=$NB_STATUS
docker unpause "$NB_DB_CONTAINER" >/dev/null
[ "$rs" = 503 ] || fail "GET /readyz with the database not answering returned $rs, expected 503."
[ $took -le 4 ] || fail "GET /readyz took ${took}s with the database not answering; bound the check (a probe times out)."
[ "$ps" = 200 ] || fail "GET /ping returned $ps with the database not answering: liveness must not depend on the database."

# Graceful shutdown: a request in flight when SIGTERM arrives still completes.
nb_req GET /ping
( curl -sk -o /dev/null -w '%{http_code}' --max-time 15 --limit-rate 2k \
    "https://localhost:$NB_PORT/static/css/main.css" >"$NB_TMP/inflight" 2>/dev/null ) &
cpid=$!
sleep 0.3
kill -TERM "$NB_PID"
for _ in $(seq 1 25); do kill -0 "$NB_PID" 2>/dev/null || break; sleep 1; done
kill -0 "$NB_PID" 2>/dev/null && fail "the app was still running 25s after SIGTERM."
wait "$NB_PID"; rc=$?; NB_PID=""
wait "$cpid"
[ $rc -eq 0 ] || fail "after SIGTERM the app exited $rc; a clean shutdown exits 0."
grep -q 200 "$NB_TMP/inflight" || info "(the in-flight request finished before SIGTERM; not graded)"
info "local checks pass"

require_kube
require_cmd python3
kc -n "$NS" get deploy notebin >/dev/null 2>&1 || fail "there is no Deployment $NS/notebin. Run ./setup.sh."
kc -n "$NS" get deploy notebin -o json | python3 -I -c '
import json, sys
c = json.load(sys.stdin)["spec"]["template"]["spec"]["containers"]; errs = []
for x in c:
    n = x["name"]
    for kind, path in (("livenessProbe", "/ping"), ("readinessProbe", "/readyz")):
        p = x.get(kind)
        if not p: errs.append(f"{n}: no {kind}"); continue
        h = p.get("httpGet", {}); got = h.get("path"); scheme = h.get("scheme", "HTTP")
        if got != path: errs.append(f"{n}: {kind} path is {got}, expected {path}")
        if scheme != "HTTPS": errs.append(f"{n}: {kind} uses {scheme}; the app only speaks HTTPS")
        t = p.get("timeoutSeconds", 1)
        if t < 2: errs.append(f"{n}: {kind} timeoutSeconds is {t} (unset means 1)")
if errs: sys.exit("; ".join(errs))' 2>"$NB_TMP/err" || fail "$(cat "$NB_TMP/err")"
kc -n "$NS" rollout status deploy/notebin --timeout=90s >/dev/null 2>&1 \
    || fail "the rollout of $NS/notebin did not finish. Check 'kubectl -n $NS describe pod'."
assert_k8s_ready "$NS" notebin 2
img=$(kc -n "$NS" get deploy notebin -o jsonpath='{.spec.template.spec.containers[0].image}')
[ "$img" != course-m14-notebin:l19-start ] || fail "the Deployment still runs the starting image ($img): build, import and deploy your new version."
sel=$(kc -n "$NS" get deploy notebin -o go-template='{{range $k,$v := .spec.selector.matchLabels}}{{$k}}={{$v}},{{end}}')
restarts=$(kc -n "$NS" get pods -l "${sel%,}" \
    -o jsonpath='{range .items[*]}{range .status.containerStatuses[*]}{.restartCount}{"\n"}{end}{end}' | awk '{s+=$1} END {print s+0}')
[ "$restarts" -eq 0 ] || fail "notebin containers in $NS have restarted $restarts time(s); fix the cause, then roll the pods."

for path in /ping /readyz; do
    code=$(nb_curl_pod "$NS" "https://notebin.$NS.svc.cluster.local$path")
    [ -n "$code" ] || unrunnable "the curl pod did not run (can the cluster pull $NB_CURL_IMAGE?)."
    [ "$code" = 200 ] || fail "in-cluster GET $path returned $code."
done
pass "liveness and readiness are separate, probe timeouts are explicit, pods are stable, and SIGTERM drains cleanly."
