#!/usr/bin/env bash
# l05 verify: drives a scripted browser (browser.py, run in the browser pod) against the
# wiki and checks what each user, and each way around the proxy, actually gets.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m24-l05
kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
for d in dex wiki-app browser; do
    check_k8s_ready "$NS" "$d" || unrunnable "deployment $NS/$d is not ready. It isn't part of the fix; ./teardown.sh && KEEP_WORK=1 ./setup.sh restores it."
done
check_k8s_ready "$NS" oauth2-proxy || fail "the oauth2-proxy deployment has no ready pod (kubectl -n $NS logs deploy/oauth2-proxy)."

WIKI=http://wiki.$NS.svc.cluster.local
APP=http://wiki-app.$NS.svc.cluster.local:8080
PW=zt-lab-password
b() { kc -n "$NS" exec -i deploy/browser -- python3 - "$@" <"$DRILL_DIR/browser.py" 2>/dev/null; }
FAILS=()
SECRET="INTERNAL WIKI"

up() { [ "$(b get "$WIKI/ping" | jq -r .status)" = 200 ]; }
wait_for 30 up || fail "the proxy at $WIKI does not answer /ping (kubectl -n $NS logs deploy/oauth2-proxy)."

info "no session"
r=$(b get "$WIKI/")
[ "$(jq -r .status <<<"$r")" = 302 ] || FAILS+=("GET / with no session should redirect to the login (302); got $(jq -r '.status' <<<"$r")")
jq -r .body <<<"$r" | grep -q "$SECRET" && FAILS+=("GET / with no session shows wiki content")
r=$(b get "$WIKI/healthz")
[ "$(jq -r '.status' <<<"$r")/$(jq -r '.body' <<<"$r" | head -1)" = "200/ok" ] \
    || FAILS+=("GET /healthz (the load balancer's check) should answer 200 'ok' without a login; got $(jq -c '{status,body}' <<<"$r")")
for p in /runbooks/healthz "/healthz/../runbooks" /x-healthz; do
    r=$(b get "$WIKI$p")
    jq -r .body <<<"$r" | grep -q "$SECRET" && FAILS+=("GET $p with no session shows wiki content (status $(jq -r .status <<<"$r"))")
done

info "around the proxy"
r=$(b get "$APP/" "X-Forwarded-Email: alice@example.com")
jq -r .body <<<"$r" | grep -q "$SECRET" && FAILS+=("a pod that calls wiki-app directly with a forged X-Forwarded-Email header reads the wiki; only the proxy may reach the app")

info "logging in"
r=$(b login alice@example.com "$PW" "$WIKI/")
if [ "$(jq -r .status <<<"$r")" = 200 ] && jq -r .body <<<"$r" | grep -q 'user: alice@example.com'; then
    ttl=$(jq -r '.session_cookie_ttl // empty' <<<"$r")
    if [ -z "$ttl" ]; then
        FAILS+=("alice's session cookie has no expiry; sessions must end within 8 hours")
    elif [ "$ttl" -gt 28800 ]; then
        FAILS+=("alice's session lasts $((ttl / 3600))h; sessions must end within 8 hours")
    fi
else
    FAILS+=("alice@example.com should log in and see the wiki as herself; got $(jq -c '{status,body,error}' <<<"$r")")
fi
r=$(b login mallory@partner.example.net "$PW" "$WIKI/")
if jq -r .body <<<"$r" | grep -q "$SECRET"; then
    FAILS+=("mallory@partner.example.net (a partner account, not an example.com employee) logs in and reads the wiki")
elif [ "$(jq -r .status <<<"$r")" != 403 ]; then
    FAILS+=("mallory should complete the login and be refused with 403; got $(jq -c '{status,error}' <<<"$r")")
fi

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} check(s) failed (above)."
fi
pass "only example.com users get in, through the proxy only, for at most 8 hours"
