#!/usr/bin/env bash
# l05 verify: namespace m21-l05 costs less than its budget and still does its job.
#   1. web answers through its LoadBalancer Service with >= 2 ready replicas; api answers
#      with >= 3; the ledger answers and still has the data setup.sh wrote to its volume
#   2. every running container requests cpu and memory, sized from data/usage.csv
#   3. the monthly cost, computed from the live namespace with data/pricing.json, is at or
#      under the budget: requests x replicas, every PVC at its requested size, one load
#      balancer per LoadBalancer Service, and log volume measured over 30 seconds
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd python3
NS=m21-l05
kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
[ -f "$DRILL_DIR/work/.ledger-token" ] || fail "work/.ledger-token is missing; run ./teardown.sh and ./setup.sh again."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# 1. still doing its job ------------------------------------------------------------------
for w in deploy/web deploy/api statefulset/ledger; do
    kc -n "$NS" get "$w" >/dev/null 2>&1 || fail "$w is gone. It serves customers; make it cheaper, don't delete it."
    kc -n "$NS" rollout status "$w" --timeout=120s >/dev/null 2>&1 || fail "$w is not fully rolled out (kubectl -n $NS get pods)."
done
get() { kc get --raw "/api/v1/namespaces/$NS/services/http:$1:http/proxy/" 2>/dev/null; }
[ "$(kc -n "$NS" get svc web -o jsonpath='{.spec.type}' 2>/dev/null)" = LoadBalancer ] \
    || fail "service web must stay type LoadBalancer: it is the storefront's internet-facing entry point."
for s in web api ledger; do
    wait_for 30 get "$s" || fail "GET / through service $s fails."
done
ready() { kc -n "$NS" get "$1" -o jsonpath='{.status.readyReplicas}' 2>/dev/null; }
[ "$(ready deploy/web)" -ge 2 ] 2>/dev/null || fail "web has fewer than 2 ready replicas; it needs two for availability."
[ "$(ready deploy/api)" -ge 3 ] 2>/dev/null || fail "api has fewer than 3 ready replicas; data/usage.csv says it needs N+1 = 3 at peak."
want_token=$(cat "$DRILL_DIR/work/.ledger-token")
got_token=$(get ledger | python3 -c 'import json,sys; print(json.load(sys.stdin).get("ledger"))' 2>/dev/null)
[ "$got_token" = "$want_token" ] || fail "the ledger answers but its data is gone (token '$got_token'). Its volume held the only copy; run ./teardown.sh and ./setup.sh to start again."

# 2 and 3. sizing and cost -----------------------------------------------------------------
# Wait until every pod has run for 35 seconds, so 30 seconds of logs mean 30 seconds.
young() {
    kc -n "$NS" get pods -o json | python3 -c '
import json, sys
from datetime import datetime, timezone
now = datetime.now(timezone.utc)
for p in json.load(sys.stdin)["items"]:
    if p["status"].get("phase") != "Running" or p["metadata"].get("deletionTimestamp"):
        continue
    st = datetime.fromisoformat(p["status"]["startTime"].replace("Z", "+00:00"))
    if (now - st).total_seconds() < 35:
        sys.exit(0)
sys.exit(1)'
}
if young; then
    info "waiting for recently started pods to run for 35 seconds"
    deadline=$(( SECONDS + 90 ))
    while young && [ $SECONDS -lt $deadline ]; do sleep 2; done
fi
info "measuring log volume for 30 seconds"
sleep 30
kc -n "$NS" get pods -o json > "$T/pods.json"
: > "$T/logbytes"
for p in $(kc -n "$NS" get pods --field-selector=status.phase=Running -o jsonpath='{.items[*].metadata.name}'); do
    printf '%s %s\n' "$p" "$(kc -n "$NS" logs "$p" --all-containers --since=30s 2>/dev/null | wc -c)" >> "$T/logbytes"
done
kc -n "$NS" get deploy,statefulset -o json > "$T/workloads.json"
kc -n "$NS" get pvc -o json > "$T/pvc.json"
kc -n "$NS" get svc -o json > "$T/svc.json"

python3 - "$DRILL_DIR" "$T" <<'PY'
import csv, json, re, sys
DIR, T = sys.argv[1], sys.argv[2]
P = json.load(open(f"{DIR}/data/pricing.json"))
usage = {r["workload"]: r for r in csv.DictReader(open(f"{DIR}/data/usage.csv"))}
U = {"Ki": 2**10, "Mi": 2**20, "Gi": 2**30, "Ti": 2**40, "k": 1e3, "M": 1e6, "G": 1e9, "T": 1e12, "": 1}
def qty(q):
    m = re.fullmatch(r"([0-9.]+)(Ki|Mi|Gi|Ti|k|M|G|T|)", str(q))
    if not m: raise ValueError(q)
    return float(m.group(1)) * U[m.group(2)]
cpu = lambda q: float(str(q)[:-1]) / 1000 if str(q).endswith("m") else float(q)

problems, lines = [], []
compute = 0.0
for w in json.load(open(f"{T}/workloads.json"))["items"]:
    name, kind = w["metadata"]["name"], w["kind"]
    reps = w["spec"].get("replicas", 1) or 0
    c_tot = m_tot = 0.0
    for c in w["spec"]["template"]["spec"]["containers"]:
        r = (c.get("resources") or {}).get("requests") or {}
        if reps and ("cpu" not in r or "memory" not in r):
            problems.append(f"{kind.lower()}/{name}: container {c['name']} must request cpu and memory")
            continue
        try:
            c_tot += cpu(r.get("cpu", 0)); m_tot += qty(r.get("memory", 0))
        except ValueError as e:
            problems.append(f"{kind.lower()}/{name}: can't parse request {e}")
    cost = reps * (c_tot * P["vcpu_month_usd"] + m_tot / 2**30 * P["gib_month_usd"])
    compute += cost
    lines.append(f"compute  {kind.lower()}/{name}: {reps} x ({c_tot*1000:.0f}m cpu, {m_tot/2**20:.0f}Mi)  ${cost:,.2f}")
    u = usage.get(name)
    if u and reps:
        if reps < int(u["min_ready_replicas"]):
            problems.append(f"{name}: {reps} replicas is below the {u['min_ready_replicas']} it needs")
        if c_tot * 1000 * reps < int(u["cpu_p95_total_m"]) - 0.5:
            problems.append(f"{name}: {reps} x {c_tot*1000:.0f}m cpu requested is less than its p95 of {u['cpu_p95_total_m']}m in total; it would be starved at peak")
        if m_tot / 2**20 < int(u["mem_p95_per_pod_mi"]) - 0.5:
            problems.append(f"{name}: {m_tot/2**20:.0f}Mi memory per pod is below its p95 of {u['mem_p95_per_pod_mi']}Mi")
disk = 0.0
for v in json.load(open(f"{T}/pvc.json"))["items"]:
    g = qty(v["spec"]["resources"]["requests"]["storage"]) / 2**30
    c = g * P["disk_gib_month_usd"]
    disk += c
    lines.append(f"disk     pvc/{v['metadata']['name']}: {g:,.0f} GiB  ${c:,.2f}")
lbs = [s["metadata"]["name"] for s in json.load(open(f"{T}/svc.json"))["items"] if s["spec"].get("type") == "LoadBalancer"]
lb = len(lbs) * P["load_balancer_month_usd"]
lines.append(f"network  {len(lbs)} load balancer(s) ({', '.join(lbs) or 'none'})  ${lb:,.2f}")
total_bytes = 0
for l in open(f"{T}/logbytes"):
    pod, b = l.split()
    total_bytes += int(b)
log_gib = total_bytes / 30 * P["seconds_per_month"] / 2**30
logs = log_gib * P["log_ingestion_gib_usd"]
lines.append(f"logging  {total_bytes/30/1024:,.1f} KiB/s -> {log_gib:,.1f} GiB a month  ${logs:,.2f}")
total = compute + disk + lb + logs
lines.append(f"TOTAL    ${total:,.2f} a month (budget ${P['budget_month_usd']:,.2f})")
print("  monthly cost of m21-l05:")
for l in lines:
    print("    " + l)
if total > P["budget_month_usd"]:
    problems.append(f"the namespace costs ${total:,.2f} a month, over its ${P['budget_month_usd']:,.2f} budget")
if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems:
        print(f"    - {p}", file=sys.stderr)
    sys.exit(1)
PY
[ $? = 0 ] || fail "m21-l05 is not yet both cheaper and healthy (list above)."
pass "m21-l05 is under budget, still serves, and the ledger kept its data."
