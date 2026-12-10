#!/usr/bin/env bash
# l02 verify: the quote service meets its latency target under the agreed load (3 req/s
# for 30 s from inside the cluster: p99 <= 150 ms, no errors) while still doing its full
# 40 ms of CPU work per request, with at least 2 Ready replicas, and inside the team's
# unchanged ResourceQuota.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
NS=m22-l02
P99_MAX=150

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."

hard=$(kc -n "$NS" get resourcequota m22-l02-quota -o json 2>/dev/null | jq -cS '.spec.hard') \
    || fail "ResourceQuota m22-l02-quota is gone. It is the team's quota: put it back (./teardown.sh && ./setup.sh)."
[ "$hard" = '{"requests.cpu":"500m","requests.memory":"512Mi"}' ] \
    || fail "ResourceQuota m22-l02-quota was changed (now $hard). The quota is not yours to change."

kc -n "$NS" get deploy quote >/dev/null 2>&1 || fail "deployment quote is missing."
kc -n "$NS" rollout status deploy/quote --timeout=120s >/dev/null 2>&1 \
    || fail "deployment quote is not fully rolled out: kubectl -n $NS rollout status deploy/quote"
ready=$(k8s_ready_replicas "$NS" quote)
[ "$ready" -ge 2 ] || fail "quote has $ready Ready replica(s); it must keep at least 2 for availability."
kc -n "$NS" wait --for=condition=Ready pod/loadgen --timeout=60s >/dev/null 2>&1 \
    || fail "pod loadgen is not Ready. Don't change it; ./teardown.sh && ./setup.sh if it's gone."

info "warming up, then 90 requests at 3/s from loadgen (about 35 s)..."
kc -n "$NS" exec loadgen -- python3 /lg/loadgen.py http://quote/ 3 9 >/dev/null 2>&1 || true
out=$(kc -n "$NS" exec loadgen -- python3 /lg/loadgen.py http://quote/ 3 90 2>&1) \
    || fail "the load generator failed: $out"
info "result: $out"
echo "$out" | jq -e . >/dev/null 2>&1 || fail "unexpected load generator output: $out"
errs=$(echo "$out" | jq '.errors'); p99=$(echo "$out" | jq '.p99 // 99999'); cpu=$(echo "$out" | jq '.min_cpu_ms // 0')
[ "$errs" -eq 0 ] || fail "$errs request(s) failed (first: $(echo "$out" | jq -r '.first_error'))."
awk -v c="$cpu" 'BEGIN{exit !(c >= 35)}' \
    || fail "requests used as little as ${cpu} ms of CPU; each quote needs its full 40 ms. Don't change the work, change how it's resourced."
awk -v p="$p99" -v m="$P99_MAX" 'BEGIN{exit !(p <= m)}' \
    || fail "p99 latency is ${p99} ms; the target is ${P99_MAX} ms. Each request needs about 40 ms of CPU: where does the rest go?"
pass "p99 ${p99} ms under 3 req/s with full CPU work per request, $ready replicas, quota unchanged."
