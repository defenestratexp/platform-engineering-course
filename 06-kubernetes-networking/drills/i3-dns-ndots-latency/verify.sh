#!/usr/bin/env bash
# Objective pass/fail for i3-dns-ndots-latency. No self-grading.
#
# Counts the questions dns-audit actually receives from checkout over a short window:
#   - every lookup of the partner's name must be a single question for the name as
#     written (no search-list expansions in front of it)
#   - checkout's lookups must still go through dns-audit (platform rule)
#   - the short internal name `ledger` must still resolve, and nothing may fail
# Either fix passes: lower ndots for the pod, or make the partner name fully
# qualified. Deleting the search list breaks `ledger`, so it fails here.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=drill-i3
kc get ns $NS >/dev/null 2>&1 || unrunnable "namespace $NS is missing - run ./setup.sh first."

kc -n $NS rollout status deploy/checkout --timeout=90s >/dev/null 2>&1 \
    || fail "checkout is not rolling out cleanly. 'kubectl -n $NS describe pod -l app=checkout' says why."
# Wait for old pods to be gone so only the current config is talking to dns-audit.
wait_for 60 bash -c "[ \$(kubectl --context $DRILL_KUBE_CONTEXT -n $NS get pods -l app=checkout --no-headers 2>/dev/null | wc -l) -eq 1 ]" \
    || fail "an old checkout pod is still terminating; run verify again in a few seconds."
sleep 14

app=$(kc -n $NS logs deploy/checkout --since=12s 2>/dev/null)
dns=$(kc -n $NS logs deploy/dns-audit --since=12s 2>/dev/null)

grep -q ' FAIL ' <<<"$app" && fail "checkout is failing lookups: $(grep -m1 ' FAIL ' <<<"$app")"
[ "$(grep -c '^ledger ok' <<<"$app")" -ge 3 ] || fail "checkout is not resolving the internal name 'ledger' any more."
[ "$(grep -c '^partner ok' <<<"$app")" -ge 3 ] || fail "checkout is not resolving the partner any more."

partner_q=$(grep -c 'partner\.example' <<<"$dns")
direct_q=$(grep -cxE 'Q api\.partner\.example\. A' <<<"$dns")
[ "$direct_q" -ge 3 ] || fail "dns-audit is not seeing checkout's partner lookups. Pod DNS has to keep going through dns-audit."
wasted=$(( partner_q - direct_q ))
[ "$wasted" -eq 0 ] || fail "each partner lookup still costs $(( partner_q / direct_q )) questions; $wasted of $partner_q in the last 12s were for names that do not exist."

pass "every partner lookup is one question, and 'ledger' still resolves."
