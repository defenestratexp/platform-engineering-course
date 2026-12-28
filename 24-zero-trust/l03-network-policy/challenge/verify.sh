#!/usr/bin/env bash
# l03 verify: makes real connections between the pods and checks which ones succeed. It
# never reads your policies; it only asks "did this request get through?".
#   allowed: frontend -> api (by Service name), api -> db (by Service name)
#   refused: everything else it tries, including a pod verify.sh creates in m24-l03 with a
#            label no policy has heard of (default deny must cover new workloads too)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
for ns in m24-l03 m24-l03-tools m24-l03-ext; do
    kc get namespace "$ns" >/dev/null 2>&1 || unrunnable "namespace $ns does not exist. Run ./setup.sh first."
done
for d in m24-l03/frontend m24-l03/api m24-l03/db m24-l03-tools/debug m24-l03-ext/probe; do
    check_k8s_ready "${d%/*}" "${d#*/}" || unrunnable "deployment $d is not ready. Don't change the workloads; re-run ./setup.sh after ./teardown.sh if they're gone."
done

NEWPOD=newcomer-$$
cleanup() { kc -n m24-l03 delete pod "$NEWPOD" --ignore-not-found --wait=false >/dev/null 2>&1; }
trap cleanup EXIT
kc -n m24-l03 run "$NEWPOD" --image=busybox:1.36.1 --restart=Never --labels=app=newcomer \
    --command -- sh -c 'mkdir -p /www && echo newcomer > /www/index.html && exec httpd -f -p 8080 -h /www' >/dev/null \
    || unrunnable "could not create a test pod in m24-l03."
kc -n m24-l03 wait --for=condition=Ready "pod/$NEWPOD" --timeout=90s >/dev/null 2>&1 \
    || unrunnable "the test pod $NEWPOD did not become ready."

podip() { kc -n "$1" get pod -l "app=$2" -o jsonpath='{.items[0].status.podIP}'; }
# get <ns/deploy or ns/pod/name> <url>: the body, or nothing if the request failed.
get() {
    local src=$1 url=$2 target
    case "$src" in */pod/*) target="pod/${src##*/}" ;; *) target="deploy/${src#*/}" ;; esac
    kc -n "${src%%/*}" exec "$target" -- wget -q -O- -T 3 "$url" 2>/dev/null
}
FAILS=()
allowed() { # src url want-body description
    local i body
    for i in 1 2 3 4 5; do
        body=$(get "$1" "$2"); [ "$body" = "$3" ] && return 0; sleep 2
    done
    FAILS+=("$4 should work, but $1 -> $2 got '${body:-no response}'")
}
refused() { # src url description
    local body; body=$(get "$1" "$2")
    [ -z "$body" ] || FAILS+=("$3 should be refused, but $1 -> $2 answered '$body'")
}

API_IP=$(podip m24-l03 api); DB_IP=$(podip m24-l03 db); FE_IP=$(podip m24-l03 frontend)
PROBE_IP=$(podip m24-l03-ext probe)
NEW_IP=$(kc -n m24-l03 get pod "$NEWPOD" -o jsonpath='{.status.podIP}')
[ -n "$API_IP" ] && [ -n "$DB_IP" ] && [ -n "$PROBE_IP" ] && [ -n "$NEW_IP" ] || unrunnable "could not read pod IPs."

info "the paths the shop needs"
allowed m24-l03/frontend "http://api/" api "frontend -> api by its Service name"
allowed m24-l03/api "http://db:5432/" db "api -> db by its Service name"

info "the paths it must not have"
refused m24-l03/frontend "http://$DB_IP:5432/" "frontend -> db"
refused m24-l03/frontend "http://db:5432/" "frontend -> db (Service)"
refused m24-l03-tools/debug "http://api.m24-l03.svc.cluster.local/" "the debug pod in m24-l03-tools (it wears the frontend's label) -> api"
refused m24-l03-tools/debug "http://$API_IP:8080/" "the debug pod -> api (pod IP)"
refused m24-l03-ext/probe "http://$API_IP:8080/" "a pod in another namespace -> api"
refused m24-l03-ext/probe "http://$FE_IP:8080/" "a pod in another namespace -> frontend"
refused m24-l03-ext/probe "http://$DB_IP:5432/" "a pod in another namespace -> db"
refused m24-l03/db "http://$API_IP:8080/" "db -> api (the database makes no outbound connections)"
refused m24-l03/db "http://$PROBE_IP:8080/" "db -> anything outside"
refused m24-l03/frontend "http://$PROBE_IP:8080/" "frontend -> a pod in another namespace (egress)"
refused m24-l03/api "http://$PROBE_IP:8080/" "api -> a pod in another namespace (egress)"
refused m24-l03-ext/probe "http://$NEW_IP:8080/" "a pod in another namespace -> a brand-new pod in m24-l03 (ingress default deny)"
refused "m24-l03/pod/$NEWPOD" "http://$PROBE_IP:8080/" "a brand-new pod in m24-l03 -> outside (egress default deny)"

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} connection check(s) failed (above)."
fi
pass "the shop's two paths work by name, and every other connection tried was refused"
