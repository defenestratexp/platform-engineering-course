#!/usr/bin/env bash
# Objective pass/fail for k1-lb-redirect-loop-client-ip. No self-grading.
#
# Asserts the SYMPTOM is gone, from the network positions that matter:
#   from a user (client, 172.31.71.50, on the edge network):
#     1. https://login.drill.test/login through the LB reaches 200 in at most 3 redirects;
#     2. the audit log records the user's own address, not the load balancer's;
#     3. a user who sends a forged X-Forwarded-For still gets logged as themselves.
#   from another workload on the backend network (batch, 172.31.72.66), straight at the app:
#     4. a plain-http request is still sent to https;
#     5. forged X-Forwarded-Proto / X-Forwarded-For headers are not believed.
# So "stop redirecting" and "believe every X-Forwarded-For" both fail here.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
cd "$DRILL_DIR"
[ -f trust/drill-ca.crt ] || unrunnable "run ./setup.sh first."
for s in client batch; do dc_running "$s" || unrunnable "the '$s' container is not running - run ./setup.sh again."; done
dc_running lb  || fail "the load balancer is not running - read 'docker compose logs lb' for why."
dc_running app || fail "login-web is not running - read 'docker compose logs app' for why."

USER_IP=172.31.71.50
BATCH_IP=172.31.72.66
FORGED=203.0.113.66
run_id=$RANDOM$RANDOM

# audited <marker> -> the client= of the newest audit line for a request carrying the marker
audited() {
    dc logs --no-log-prefix app 2>/dev/null | grep -F "probe=$1" | tail -1 | sed -n 's/.* client=\([^ ]*\) .*/\1/p'
}
user_get() {   # user_get <marker> [curl args...] -> "<status> <redirects followed>"
    local m=$1; shift
    dc_exec client curl -s -o /dev/null -w '%{http_code} %{num_redirects}' -L --max-redirs 3 --max-time 10 \
        --cacert /trust/drill-ca.crt --resolve login.drill.test:443:172.31.71.10 "$@" \
        "https://login.drill.test/login?probe=$m" 2>/dev/null
}

wait_for 15 dc_exec client curl -s -o /dev/null --max-time 2 --cacert /trust/drill-ca.crt \
    --resolve login.drill.test:443:172.31.71.10 https://login.drill.test/ \
    || fail "a user cannot complete a TLS connection to the load balancer at all - check 'docker compose logs lb'."

# 1. the loop
read -r code hops <<<"$(user_get "u$run_id")"
case "$code" in
    200) ;;
    301|302|303|307|308) fail "the login page still redirects: more than 3 redirects without reaching it (last status $code)." ;;
    *) fail "https://login.drill.test/login through the load balancer returned '${code:-nothing}', not 200." ;;
esac
info "user reaches the login page through the LB: 200 after ${hops:-0} redirect(s)"

# 2. the audit trail
sleep 1
got=$(audited "u$run_id")
[ -n "$got" ] || fail "login-web wrote no audit line for the user's request - the audit trail is gone."
[ "$got" = "$USER_IP" ] || fail "the audit log records the user (who is $USER_IP) as '$got'."
info "audit log records the user as $got"

# 3. a user lying about who they are
read -r code _ <<<"$(user_get "f$run_id" -H "X-Forwarded-For: $FORGED")"
[ "$code" = 200 ] || fail "a user request carrying its own X-Forwarded-For header got '$code', not 200."
sleep 1
got=$(audited "f$run_id")
[ "$got" = "$USER_IP" ] || fail "a user who sent 'X-Forwarded-For: $FORGED' was logged as '$got' - users can pick the address the audit log shows."
info "a forged X-Forwarded-For from a user is ignored"

# 4 + 5. another workload on the backend network, straight at the app
batch_get() {   # batch_get <marker> [curl args...] -> status, 000 if it cannot connect
    local m=$1; shift
    dc_exec batch curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" "http://172.31.72.20:8000/login?probe=$m" 2>/dev/null
}
code=$(batch_get "p$run_id")
if [ "$code" = 000 ] || [ -z "$code" ]; then
    info "batch cannot reach login-web directly at all; skipping the direct-caller checks"
else
    case "$code" in 3*) ;; *) fail "a plain-http request straight to login-web got '$code' instead of being sent to https." ;; esac
    code=$(batch_get "s$run_id" -H 'X-Forwarded-Proto: https' -H "X-Forwarded-For: $FORGED")
    case "$code" in 3*) ;; *) fail "the batch workload ($BATCH_IP) sent 'X-Forwarded-Proto: https' straight to login-web over plain http and was believed (got '$code', not a redirect)." ;; esac
    sleep 1
    got=$(audited "s$run_id")
    [ "$got" = "$BATCH_IP" ] || fail "the batch workload ($BATCH_IP) sent 'X-Forwarded-For: $FORGED' straight to login-web and was logged as '$got'."
    info "direct callers on the backend network are still sent to https and cannot forge their address"
fi

pass "users reach the login page through the LB, and the audit log records who they really are."
