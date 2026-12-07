#!/usr/bin/env bash
# l04 verify: watches orders and the namespace resolver for a short window and checks:
#   - ns-dns is untouched (platform-owned)
#   - every orders request resolves both dependencies, with no failures
#   - the partner answer is the partner's address, and the inventory answer is the
#     address of pod inventory-0 itself
#   - every question orders sends reaches ns-dns, and each one is the single question
#     that succeeds: an A query for the partner's name or for inventory-0's per-pod name,
#     answered NOERROR. No search-list misses, no NXDOMAIN, nothing else.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m06-l04
kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."

# ns-dns is the platform's, and must be as setup left it.
KUBE_DNS=$(kc -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')
want=$(sed "s/__KUBE_DNS__/$KUBE_DNS/" "$DRILL_DIR/manifests/10-ns-dns.yaml" \
    | awk '/^  Corefile: \|/{f=1; next} f && /^---/{exit} f' | sed 's/^    //')
got=$(kc -n "$NS" get configmap ns-dns -o jsonpath='{.data.Corefile}' 2>/dev/null)
[ "$(printf '%s' "$got" | sed '/^$/d')" = "$(printf '%s' "$want" | sed '/^$/d')" ] \
    || fail "the ns-dns Corefile was changed. It belongs to the platform team; put it back (./teardown.sh && ./setup.sh) and fix the clients."
kc -n "$NS" rollout status deploy/ns-dns --timeout=60s >/dev/null 2>&1 || fail "ns-dns is not running."
[ "$(kc -n "$NS" get deploy ns-dns -o jsonpath='{.spec.template.spec.containers[0].image}')" = coredns/coredns:1.12.1 ] \
    || fail "the ns-dns Deployment was changed. Leave it as it was."

kc -n "$NS" rollout status statefulset/inventory --timeout=90s >/dev/null 2>&1 || fail "statefulset inventory is not fully ready."
inv0=$(kc -n "$NS" get pod inventory-0 -o jsonpath='{.status.podIP}' 2>/dev/null)
[ -n "$inv0" ] || fail "pod inventory-0 does not exist."

kc -n "$NS" rollout status deploy/orders --timeout=120s >/dev/null 2>&1 \
    || fail "orders is not rolling out. 'kubectl -n $NS describe pod -l app=orders' says why."
one_pod() { [ "$(kc -n "$NS" get pods -l app=orders --no-headers 2>/dev/null | wc -l)" -eq 1 ]; }
wait_for 60 one_pod || fail "an old orders pod is still terminating; run verify again in a few seconds."
orders_ip=$(kc -n "$NS" get pods -l app=orders -o jsonpath='{.items[0].status.podIP}')

info "watching orders and ns-dns for 14 seconds"
sleep 14
app=$(kc -n "$NS" logs deploy/orders --since=12s 2>/dev/null | grep '^req ')
dns=$(kc -n "$NS" logs deploy/ns-dns --since=12s 2>/dev/null | grep -F "] $orders_ip ")

reqs=$(grep -c . <<<"$app")
[ "$reqs" -ge 3 ] || fail "orders logged only $reqs requests in 12s; it should do one every 2 seconds plus lookup time. Lookups are too slow."
bad=$(grep -m1 'FAIL' <<<"$app") && fail "orders is failing lookups: $bad"
grep -v -q "partner=192\.0\.2\.10 " <<<"$app" && fail "orders resolved the partner to the wrong address: $(grep -v -m1 'partner=192\.0\.2\.10 ' <<<"$app")"
grep -v -q "inventory=$inv0 " <<<"$app" && fail "orders resolved inventory to something other than pod inventory-0 ($inv0): $(grep -v -m1 "inventory=$inv0 " <<<"$app")"

[ -n "$dns" ] || fail "ns-dns received no questions from orders ($orders_ip). Platform rule: pod DNS goes through ns-dns, and only ns-dns."
# Log lines look like: [INFO] 10.42.1.7 A api.partner.example. NOERROR
total=$(grep -c . <<<"$dns")
partner_ok=$(grep -cE " A api\.partner\.example\. NOERROR$" <<<"$dns")
inv_ok=$(grep -cE " A inventory-0\.[a-z0-9-]+\.$NS\.svc\.cluster\.local\. NOERROR$" <<<"$dns")
[ "$partner_ok" -ge 3 ] && [ "$inv_ok" -ge 3 ] \
    || fail "ns-dns isn't seeing every lookup from orders (partner: $partner_ok, inventory-0: $inv_ok answered queries in 12s). Is another resolver answering first?"
wasted=$(( total - partner_ok - inv_ok ))
if [ "$wasted" -ne 0 ]; then
    example=$(grep -vE " A (api\.partner\.example|inventory-0\.[a-z0-9-]+\.$NS\.svc\.cluster\.local)\. NOERROR$" <<<"$dns" | head -1 | sed 's/^\[INFO\] //')
    fail "$wasted of orders' $total DNS questions in the last 12s were wasted (e.g. '$example'). Each lookup should cost exactly one question."
fi

pass "$reqs requests, $total DNS questions: one per lookup, all answered, all through ns-dns."
