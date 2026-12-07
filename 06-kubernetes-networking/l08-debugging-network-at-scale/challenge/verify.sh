#!/usr/bin/env bash
# m06-l08 verify: checks the user's path end to end from inside storefront (name
# resolution, then HTTP to catalog by its Service name), and that the security
# requirement still holds: storefront must not be able to reach ledger.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m06-l08

kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
for d in catalog storefront ledger; do
    assert_k8s_ready "$NS" "$d" 1 "If you deleted it, run ./teardown.sh && ./setup.sh."
done
kc -n "$NS" rollout status deploy/storefront --timeout=60s >/dev/null 2>&1 \
    || fail "storefront is still rolling out; run verify again in a moment."

# in_storefront <python code>: runs in the storefront container, prints one line.
in_storefront() { kc -n "$NS" exec deploy/storefront -- python3 -c "$1" 2>&1 | tail -1; }

info "1. name resolution from storefront"
for name in catalog catalog.$NS.svc.cluster.local ledger.$NS.svc.cluster.local; do
    out=$(in_storefront "
import socket, threading
r = {}
def go():
    try: r['ok'] = socket.gethostbyname('$name')
    except Exception as e: r['err'] = type(e).__name__
t = threading.Thread(target=go, daemon=True); t.start(); t.join(6)
print(r.get('ok') or 'FAIL ' + r.get('err', 'timeout'))")
    case "$out" in
        FAIL*|"") fail "storefront cannot resolve '$name' ($out)." ;;
        *) info "ok   $name -> $out" ;;
    esac
done

info "2. HTTP from storefront to catalog, the way the app calls it"
for i in 1 2 3 4 5 6; do
    out=$(in_storefront "
import urllib.request
try:
    with urllib.request.urlopen('http://catalog/products', timeout=4) as r:
        print(r.status, r.read().decode().strip())
except Exception as e:
    print('FAIL', type(e).__name__, getattr(e, 'reason', e))")
    case "$out" in
        '200 {"service": "catalog"'*) ;;
        *) fail "request $i from storefront to http://catalog/products failed: $out" ;;
    esac
done
info "ok   6 of 6 requests answered by catalog"

info "3. the security requirement: storefront must not reach ledger"
out=$(in_storefront "
import socket
try:
    socket.create_connection(('ledger.$NS.svc.cluster.local', 8080), timeout=3).close(); print('CONNECTED')
except Exception as e:
    print('BLOCKED', type(e).__name__)")
case "$out" in
    BLOCKED*) info "ok   storefront -> ledger:8080 is blocked ($out)" ;;
    *) fail "storefront can open a connection to ledger:8080. SEC-88 says it must not; the fix can't loosen the policy that far." ;;
esac
out=$(kc -n "$NS" exec deploy/catalog -- python3 -c "
import urllib.request
print(urllib.request.urlopen('http://ledger:8080/', timeout=4).status)" 2>&1 | tail -1)
[ "$out" = 200 ] || fail "catalog can no longer reach ledger ($out). Only storefront's access should be blocked."

pass "storefront reaches catalog by name, and still cannot reach ledger"
