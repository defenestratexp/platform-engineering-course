#!/usr/bin/env bash
# Objective pass/fail for k2-lb-healthcheck-firewall. No self-grading.
#
# Restarts the backends first, so the firewall they run is the one loaded from
# firewall/rules.v4 at start: a rule typed into a running container, gone on the
# next restart, does not count. Then asserts:
#   1. the LB marks both backends UP, and users get 200 from both through it;
#   2. the health checks still mean something: a backend that reports itself draining
#      is taken out of rotation, and comes back when it stops;
#   3. the hardening still holds: inbound policy is DROP on every backend, and another
#      workload on the same network (reports, 172.31.74.66) cannot reach either backend.
# So "accept everything" fails here, and so does pointing the checks somewhere that
# always answers.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_compose
require_cmd curl
cd "$DRILL_DIR"
[ -f firewall/rules.v4 ] || unrunnable "run ./setup.sh first."
dc_running reports || unrunnable "the 'reports' container is not running - run ./setup.sh again."
dc_running lb || fail "the load balancer is not running - read 'docker compose logs lb' for why."

STATS='http://127.0.0.1:9447/stats;csv'
BACKENDS="web1 web2"

info "restarting web1 and web2 so they load firewall/rules.v4 from scratch"
dc restart web1 web2 >/dev/null 2>&1
sleep 2
for b in $BACKENDS; do
    dc_running "$b" || fail "$b did not come back after a restart - 'docker compose logs $b' (does firewall/rules.v4 load?)."
done

status() {   # status <server> -> its status column on the LB stats page (UP, DOWN, ...)
    curl -s --max-time 3 "$STATS" 2>/dev/null | awk -F, -v s="$1" '$2 == s && $1 != "stats" { print $18; exit }'
}
is_up()     { [ "$(status "$1")" = UP ]; }
is_not_up() { local s; s=$(status "$1"); [ -n "$s" ] && [ "$s" != UP ]; }

curl -s --max-time 3 "$STATS" >/dev/null 2>&1 || fail "the LB stats page ($STATS) does not answer, so backend health cannot be read."

# 1. healthy, and serving
for b in $BACKENDS; do
    wait_for 20 is_up "$b" || fail "the load balancer still has $b as '$(status "$b")', not UP."
done
info "the LB marks web1 and web2 UP"
seen=""
for _ in 1 2 3 4 5 6; do
    out=$(curl -s --max-time 3 -w ' %{http_code}' http://127.0.0.1:9446/) || out=""
    case "$out" in *" 200") seen="$seen $(sed -n 's/.*served by \([a-z0-9]*\).*/\1/p' <<<"$out")" ;;
                  *) fail "a user request through the LB got '${out##* }', not 200." ;; esac
done
for b in $BACKENDS; do
    grep -qw "$b" <<<"$seen" || fail "six user requests through the LB never reached $b (served by:$seen)."
done
info "users get 200 through the LB, from both backends"

# 2. the checks are real
dc_exec web2 touch /tmp/drain
trap 'dc_exec web2 rm -f /tmp/drain >/dev/null 2>&1' EXIT
wait_for 20 is_not_up web2 \
    || fail "web2 reported itself unhealthy (its /healthz returns 503), but the LB kept it UP. The health checks are not checking its health."
dc_exec web2 rm -f /tmp/drain
wait_for 20 is_up web2 || fail "web2 recovered, but the LB did not mark it UP again."
info "a draining backend is taken out of rotation and brought back"

# 3. the hardening
for b in $BACKENDS; do
    pol=$(dc_exec "$b" iptables -S INPUT 2>/dev/null | head -1)
    [ "$pol" = "-P INPUT DROP" ] || fail "$b's inbound policy is '${pol:-unreadable}', not DROP. The hardening was default deny."
done
info "inbound policy is DROP on both backends"
for b in $BACKENDS; do
    ip=$(dc_exec "$b" hostname -i 2>/dev/null | awk '{print $1}')
    for port in 8080 8081; do
        if dc_exec reports curl -s -o /dev/null --max-time 3 "http://$ip:$port/" >/dev/null 2>&1; then
            fail "the reports workload (172.31.74.66) can reach $b on port $port directly. Only the load balancer should."
        fi
    done
done
info "the reports workload cannot reach the backends on 8080 or 8081"

pass "both backends are healthy behind the LB, health checks work, and nothing else gets in."
