#!/usr/bin/env bash
# l02 verify: asks the SPIRE agent's Workload API, from inside each pod, which SVIDs that
# pod is issued, and checks them against the contract. It never reads the registration
# entries themselves; only what each workload actually receives counts.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-zt/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
zt_require
for ns in m24-l02 m24-l02-sandbox spire; do
    kc get namespace "$ns" >/dev/null 2>&1 || unrunnable "namespace $ns does not exist on $ZT_CLUSTER. Run ./setup.sh first."
done
for d in m24-l02/orders m24-l02/payments m24-l02/reports m24-l02/debug m24-l02-sandbox/orders spire/spire-agent; do
    if [ "$d" = spire/spire-agent ]; then
        kc -n spire rollout status ds/spire-agent --timeout=5s >/dev/null 2>&1 || unrunnable "the SPIRE agent is not ready."
    else
        check_k8s_ready "${d%/*}" "${d#*/}" || unrunnable "deployment $d is not ready. The workloads aren't part of the fix."
    fi
done

# The agent refreshes its cache of entries every few seconds; give a change time to land.
info "waiting 15s for the agent to sync the latest entries"
sleep 15
TD=spiffe://zt.example
# svids <ns/deploy>: one line per SVID the pod receives: "<spiffe id> <lifetime seconds>".
svids() {
    kc -n "${1%/*}" exec "deploy/${1#*/}" -c workload -- \
        /opt/spire/bin/spire-agent api fetch x509 -timeout 5s -socketPath /run/spire/sockets/agent.sock 2>/dev/null \
    | python3 -c '
import re, sys
from datetime import datetime
fmt = "%Y-%m-%d %H:%M:%S %z"
cur = None
for line in sys.stdin:
    k, _, v = line.partition(":")
    v = v.strip()
    if k == "SPIFFE ID":
        cur = {"id": v}
    elif cur is not None and k == "SVID Valid After":
        cur["a"] = datetime.strptime(v.rsplit(" ", 1)[0], fmt)
    elif cur is not None and k == "SVID Valid Until":
        b = datetime.strptime(v.rsplit(" ", 1)[0], fmt)
        print(cur["id"], int((b - cur["a"]).total_seconds()))
        cur = None'
}
FAILS=()
want_one() { # ns/deploy expected-id
    local got n id life
    got=$(svids "$1"); n=$(grep -c . <<<"$got")
    if [ "$n" -eq 0 ]; then FAILS+=("$1 gets no SVID; it should get exactly $2"); return; fi
    if [ "$n" -gt 1 ]; then FAILS+=("$1 gets $n SVIDs ($(cut -d' ' -f1 <<<"$got" | tr '\n' ' ')); it should get exactly one, $2"); return; fi
    read -r id life <<<"$got"
    [ "$id" = "$2" ] || FAILS+=("$1 gets $id; it should get $2")
    # 1h plus a minute: SPIRE backdates NotBefore by a few seconds for clock skew.
    [ "$life" -le 3660 ] || FAILS+=("$1's SVID is valid for $((life / 3600))h; workload SVIDs must live 1h or less")
}
want_none() { # ns/deploy why
    local got; got=$(svids "$1")
    [ -z "$got" ] || FAILS+=("$1 gets $(cut -d' ' -f1 <<<"$got" | tr '\n' ' ')but $2")
}

want_one m24-l02/orders   "$TD/ns/m24-l02/sa/orders"
want_one m24-l02/payments "$TD/ns/m24-l02/sa/payments"
want_one m24-l02/reports  "$TD/ns/m24-l02/sa/reports"
want_none m24-l02/debug "the debug pod runs as the default ServiceAccount and must get no identity"
want_none m24-l02-sandbox/orders "the sandbox copy of orders (same ServiceAccount name, another namespace) must get no identity"

# A workload nobody registered: a new ServiceAccount in m24-l02 must get nothing.
SA=verify-$$
cleanup() { kc -n m24-l02 delete deploy "$SA" sa "$SA" --ignore-not-found --wait=false >/dev/null 2>&1; }
trap cleanup EXIT
kc -n m24-l02 create sa "$SA" >/dev/null
kc -n m24-l02 get deploy debug -o json | python3 -c '
import json, sys
d = json.load(sys.stdin); n = sys.argv[1]
d = {"apiVersion": "apps/v1", "kind": "Deployment", "metadata": {"name": n, "namespace": "m24-l02"},
     "spec": {"selector": {"matchLabels": {"app": n}},
              "template": {"metadata": {"labels": {"app": n}}, "spec": d["spec"]["template"]["spec"]}}}
d["spec"]["template"]["spec"]["serviceAccountName"] = n
print(json.dumps(d))' "$SA" | kc apply -f - >/dev/null || unrunnable "could not create the test workload."
kc -n m24-l02 rollout status "deploy/$SA" --timeout=90s >/dev/null 2>&1 || unrunnable "the test workload did not become ready."
want_none "m24-l02/$SA" "a brand-new ServiceAccount nobody registered must get no identity"

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} identity check(s) failed (above)."
fi
pass "each workload gets exactly its own short-lived SPIFFE ID, and nothing else gets one"
