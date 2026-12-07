#!/usr/bin/env bash
# l01 verify, two parts.
#   A (offline): checks work/upgrade-plan.json against cluster-facts.json by
#     simulating it: version rules, skew after every step, quota for the
#     chosen strategies, the maintenance window and the freeze exclusion.
#   B (k3d): plays a node-pool surge upgrade against the web Deployment in
#     m09-l01: drains every node that hosts a web pod, one node at a time
#     (only web pods are evicted), uncordons it, and requires that the load
#     loop saw zero failed requests throughout.
# Nodes this script cordons are always uncordoned, even on failure or Ctrl-C.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
NS=m09-l01
PLAN="$DRILL_DIR/work/upgrade-plan.json"
[ -f "$PLAN" ] || fail "work/upgrade-plan.json is missing. Run ./setup.sh first."

# ------------------------------------------------------------- part A ----
echo "Part A: the upgrade plan"
python3 - "$DRILL_DIR/cluster-facts.json" "$PLAN" <<'PY'
import datetime as dt, hashlib, json, sys

facts = json.load(open(sys.argv[1]))
try:
    plan = json.load(open(sys.argv[2]))
except ValueError as e:
    print(f"  upgrade-plan.json is not valid JSON: {e}"); sys.exit(1)
errs = []
def err(m): errs.append(m)
def minor(v): return tuple(int(x) for x in str(v).split("-")[0].split(".")[:2])

# target version
cp_minor = minor(facts["cluster"]["currentMasterVersion"])
tv = plan.get("target_version")
valid = facts["serverConfig"]["validVersions"]
if tv not in valid:
    err("target_version: not a version the cluster's release channel offers (see serverConfig).")
elif minor(tv) != (cp_minor[0], cp_minor[1] + 1):
    err("target_version: this upgrade is to the next minor version.")
target = minor(tv) if tv in valid else (cp_minor[0], cp_minor[1] + 1)

# steps: simulate
pools = {p["name"]: minor(p["version"]) for p in facts["nodePools"]}
cp = cp_minor
done_order = []
for i, st in enumerate(plan.get("steps") or [], 1):
    t, m = st.get("target"), st.get("minor")
    try:
        m = minor(m)
    except (ValueError, TypeError):
        err(f"step {i}: minor must look like \"1.35\"."); break
    if t == "control-plane":
        if m != (cp[0], cp[1] + 1):
            err(f"step {i}: the control plane moves one minor version at a time, and only forward."); break
        cp = m
    elif t in pools:
        if m <= pools[t]:
            err(f"step {i}: {t} is already at or past that version."); break
        if m > cp:
            err(f"step {i}: {t} can't run a newer minor than the control plane."); break
        pools[t] = m
        done_order.append(t)
    else:
        err(f"step {i}: unknown target '{t}' (use control-plane or a node pool name)."); break
    bad = [p for p, v in pools.items() if cp[1] - v[1] > 2]
    if bad:
        err(f"step {i}: after it, {', '.join(bad)} would be outside GKE's supported version skew."); break
else:
    if cp != target or any(v != target for v in pools.values()):
        err("steps: at the end, the control plane and every node pool must be on the target minor.")
    reach = {}
    for i, st in enumerate(plan.get("steps") or []):
        if st.get("target") in ("general", "payments") and minor(st.get("minor")) == target:
            reach[st["target"]] = i
    if reach.get("payments", 0) < reach.get("general", 0):
        err("steps: the team's risk order is not respected.")

# pools: strategies against quota and requirements
q = facts["quota"]
fp = {p["name"]: p for p in facts["nodePools"]}
pp = plan.get("pools") or {}
def num(x):
    return x if isinstance(x, int) and not isinstance(x, bool) else None

g = pp.get("general", {})
ms, mu = num(g.get("max_surge")), num(g.get("max_unavailable"))
if g.get("strategy") != "SURGE" or ms is None or mu is None:
    err("pools.general: needs strategy SURGE with integer max_surge and max_unavailable.")
else:
    f = fp["general"]
    if mu != 0:
        err("pools.general: this setting would drop serving capacity during the upgrade.")
    if ms < 1:
        err("pools.general: with these settings the upgrade can't make progress.")
    if ms * f["vcpusPerNode"] > q["spareVcpus"] or ms > q["spareNodeIpsInSubnet"]:
        err("pools.general: the surge nodes don't fit in the spare quota or subnet addresses.")
    if ms > f["nodesPerZone"]:
        err("pools.general: max_surge is larger than GKE will use (think about how surge works across zones).")

p = pp.get("payments", {})
if p.get("strategy") != "BLUE_GREEN":
    err("pools.payments: this strategy doesn't meet the payments requirement.")
else:
    f = fp["payments"]
    n = f["nodesPerZone"] * len(facts["cluster"]["locations"])
    if n * f["vcpusPerNode"] > q["spareVcpus"] or n > q["spareNodeIpsInSubnet"]:
        err("pools.payments: the new pool would not fit in quota.")  # (it does fit with these facts)
    soak = num(p.get("node_pool_soak_seconds"))
    if soak is None or soak < 3600 or soak > 7 * 24 * 3600:
        err("pools.payments: node_pool_soak_seconds doesn't meet the requirement (or exceeds GKE's limit).")

gp = pp.get("gpu-inference", {})
ms, mu = num(gp.get("max_surge")), num(gp.get("max_unavailable"))
if gp.get("strategy") != "SURGE" or ms is None or mu is None:
    err("pools.gpu-inference: needs strategy SURGE with integer max_surge and max_unavailable.")
elif ms != 0 or mu < 1:
    err("pools.gpu-inference: these settings can't work with the GPU quota.")
elif mu > fp["gpu-inference"]["nodesPerZone"]:
    err("pools.gpu-inference: max_unavailable is larger than GKE will use per zone.")

lb = pp.get("legacy-batch", {})
ms, mu = num(lb.get("max_surge")), num(lb.get("max_unavailable"))
if lb.get("strategy") != "SURGE" or ms is None or mu is None:
    err("pools.legacy-batch: needs strategy SURGE with integer max_surge and max_unavailable.")
elif ms != 0 or not (1 <= mu <= 2):
    err("pools.legacy-batch: these settings break its requirement.")

# maintenance window
mw = plan.get("maintenance_window") or {}
rules = facts["teamRules"]
try:
    h, m = (int(x) for x in str(mw.get("start_utc")).split(":"))
    start = h * 60 + m
    dur = mw.get("duration_hours")
    days = mw.get("days") or []
    lo = int(rules["lowTrafficUtc"]["start"][:2]) * 60
    hi = int(rules["lowTrafficUtc"]["end"][:2]) * 60
    if not isinstance(dur, (int, float)) or dur < 4:
        err("maintenance_window: too short for GKE to count it.")
    elif start < lo or start + dur * 60 > hi:
        err("maintenance_window: not inside the low-traffic hours.")
    if not days or any(d not in ("MO", "TU", "WE", "TH", "FR", "SA", "SU") for d in days):
        err("maintenance_window: days must be a non-empty list like [\"TU\", \"WE\"].")
    elif any(d in rules["noChangeDays"] for d in days):
        err("maintenance_window: includes a no-change day.")
    elif isinstance(dur, (int, float)) and len(set(days)) * dur * 92 / 7 < 48:
        err("maintenance_window: not enough availability for GKE's minimum.")
except (ValueError, TypeError):
    err("maintenance_window: start_utc must be \"HH:MM\".")

# exclusion
ex = plan.get("exclusion") or {}
fz = rules["freeze"]
try:
    s, e = dt.date.fromisoformat(ex.get("start")), dt.date.fromisoformat(ex.get("end"))
    fs, fe = dt.date.fromisoformat(fz["start"]), dt.date.fromisoformat(fz["end"])
    if s > fs or e < fe:
        err("exclusion: doesn't cover the whole freeze.")
    elif (fs - s).days > 3 or (e - fe).days > 3:
        err("exclusion: much longer than the freeze; blocks upgrades for no reason.")
except (ValueError, TypeError):
    err("exclusion: start and end must be dates like 2026-12-18.")
scope = str(ex.get("scope") or "").upper()
if hashlib.sha256(f"m09-l01:exclusion-scope:{scope}".encode()).hexdigest() != \
        "3d6da3dab7ec03d05946b0b2ad08a2c397bf75ac5ef7f592566a158ba1509606":
    err("exclusion: that scope doesn't match the freeze requirement.")

for e in dict.fromkeys(errs):
    print("  " + e)
sys.exit(1 if errs else 0)
PY
plan_rc=$?
[ $plan_rc -eq 0 ] && info "plan: OK"

# ------------------------------------------------------------- part B ----
echo "Part B: drain under load"
require_kube
kc get ns "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS is missing; run ./setup.sh first."
kc -n "$NS" get pod load >/dev/null 2>&1 || unrunnable "the load pod is missing; run ./teardown.sh then ./setup.sh."
kc -n "$NS" wait --for=condition=Ready pod/load --timeout=60s >/dev/null 2>&1 \
    || unrunnable "the load pod is not Ready."

CORDONED=()
restore() {
    for n in "${CORDONED[@]}"; do kc uncordon "$n" >/dev/null 2>&1; done
}
trap restore EXIT INT TERM

assert_k8s_ready "$NS" web 1 "the web Deployment must be serving before the drill starts."
sleep 2
start=$(date -u +%s)
since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
drain_rc=0
nodes=$(kc -n "$NS" get pods -l app=web -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{end}' | sort -u)
[ -n "$nodes" ] || fail "no web pods are scheduled."
for n in $nodes; do
    if [ "$(kc get node "$n" -o jsonpath='{.spec.unschedulable}')" = "true" ]; then
        info "skipping $n: it was already cordoned before verify ran"; continue
    fi
    info "draining web pods from $n"
    CORDONED+=("$n")
    if ! kc drain "$n" --pod-selector=app=web --ignore-daemonsets --delete-emptydir-data \
            --timeout=90s >/dev/null 2>&1; then
        drain_rc=1
        kc uncordon "$n" >/dev/null 2>&1
        info "the drain of $n did not finish within 90s (eviction was refused)"
        break
    fi
    kc uncordon "$n" >/dev/null 2>&1
    wait_for 120 kc -n "$NS" rollout status deploy/web --timeout=5s || { drain_rc=1; info "web did not recover after draining $n"; break; }
done
sleep 5
restore; CORDONED=()

log=$(kc -n "$NS" logs load --since-time="$since" 2>/dev/null)
ok=$(awk -v s="$start" '$1 >= s && $2 == "ok"' <<<"$log" | wc -l)
bad=$(awk -v s="$start" '$1 >= s && $2 == "FAIL"' <<<"$log" | wc -l)
info "requests during the drill: $ok ok, $bad failed"
drill_rc=0
if [ $drain_rc -ne 0 ]; then
    info "drill: a drain could not complete; GKE's surge upgrade would wait (up to an hour) and then force it."
    drill_rc=1
elif [ "$bad" -gt 0 ]; then
    info "drill: requests failed while web pods were evicted."
    drill_rc=1
elif [ "$ok" -lt 20 ]; then
    info "drill: too few requests were recorded to judge (is the load pod running?)."
    drill_rc=1
else
    info "drill: OK"
fi

[ $plan_rc -eq 0 ] && [ $drill_rc -eq 0 ] && pass "the plan holds and web survives a drain with zero failed requests"
[ $plan_rc -ne 0 ] && [ $drill_rc -ne 0 ] && fail "both the plan and the drill need work."
[ $plan_rc -ne 0 ] && fail "the plan needs work (part A)."
fail "web does not survive a node drain cleanly (part B)."
