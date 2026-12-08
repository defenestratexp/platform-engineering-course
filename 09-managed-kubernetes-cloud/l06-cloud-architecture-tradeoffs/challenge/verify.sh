#!/usr/bin/env bash
# l06 verify, offline and deterministic.
# Reads the inputs (requirements, regions, price sheet, strategy catalogue) and
# work/decisions.yaml. For every workload it:
#   - recomputes, from the inputs, the monthly cost, RTO and RPO of every DR
#     strategy in every region the residency rules allow, and checks that the
#     chosen strategy and region are the cheapest combination that meets the
#     RTO and RPO;
#   - checks the stated cost, RTO, RPO and budget flag against the recomputed
#     values for the choice made;
#   - does the same for the network topology (feasibility rules and cost);
#   - checks the ADR fields are present and filled in.
# The model is the one written out in README.md; nothing is hidden in here.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "Python's yaml module is missing (pip install pyyaml, or apt install python3-yaml)."
[ -f "$DRILL_DIR/work/decisions.yaml" ] || fail "work/decisions.yaml is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" <<'PY'
import json, math, os, sys
from decimal import Decimal as D, ROUND_HALF_UP
import yaml

root = sys.argv[1]
inp = lambda n: json.load(open(os.path.join(root, "inputs", n)), parse_float=D)
req = inp("requirements.json")["workloads"]
regions = inp("regions.json")["regions"]
price = inp("price-sheet.json")
cat = inp("strategies.json")
H, DAYS = D(price["hours_per_month"]), D(price["days_per_month"])
CENT = D("0.01")


def money(x):
    return x.quantize(CENT, rounding=ROUND_HALF_UP)


def dr_eval(w, strat, region):
    s = cat["strategies"][strat]
    app = math.ceil(D(w["peak_rps"]) / D(w["rps_per_vcpu"]))
    standby_app = math.ceil(D(app) * D(s["standby_app_fraction"]))
    standby_db = D(w["db_vcpu"]) * D(s["standby_db_fraction"])
    compute = (D(standby_app) + standby_db) * price["vcpu_hour"][region] * H
    store_key = "backup_storage_gb_month" if s["storage"] == "backup" else "replica_storage_gb_month"
    storage = D(w["data_gb"]) * price[store_key][region]
    transfer = D(w["change_gb_per_day"]) * DAYS * price["inter_region_transfer_gb"][w["primary_region"]]
    if "rto_minutes" in s:
        rto = int(s["rto_minutes"])
    else:
        rto = int(cat["provision_minutes"]) + math.ceil(D(w["data_gb"]) / D(cat["restore_gb_per_minute"]))
    return money(compute + storage + transfer), rto, int(s["rpo_minutes"])


def dr_candidates(w):
    out = []
    for r, meta in regions.items():
        if r == w["primary_region"] or meta["jurisdiction"] not in w["residency"]:
            continue
        for st in cat["strategies"]:
            cost, rto, rpo = dr_eval(w, st, r)
            if rto <= w["rto_minutes"] and rpo <= w["rpo_minutes"]:
                out.append((cost, st, r))
    return sorted(out)


def net_eval(w, choice):
    n, p = w["network"], price["network"]
    v = n["vpcs"]
    if choice == "peering":
        ok = (not n["needs_transitive"] and not n["overlapping_cidrs"]
              and v * (v - 1) // 2 <= p["peering"]["max_mesh_links"])
        cost = D(n["gb_month"]) * p["peering"]["per_gb"]
    elif choice == "transit_hub":
        ok = not n["overlapping_cidrs"]
        cost = D(v) * p["transit_hub"]["attachment_hour"] * H + D(n["gb_month"]) * p["transit_hub"]["per_gb"]
    elif choice == "private_endpoint":
        ok = n["one_way_service"] and not n["needs_transitive"]
        cost = (D(v - 1) * D(n["azs"]) * p["private_endpoint"]["endpoint_hour"] * H
                + D(n["gb_month"]) * p["private_endpoint"]["per_gb"])
    else:
        return None
    return ok, money(cost)


def num(x):
    try:
        return D(str(x))
    except Exception:
        return None


try:
    doc = yaml.safe_load(open(os.path.join(root, "work", "decisions.yaml"))) or {}
except yaml.YAMLError as e:
    print(f"  work/decisions.yaml is not valid YAML: {e}"); sys.exit(1)
decisions = doc.get("decisions") if isinstance(doc, dict) else None
if not isinstance(decisions, list):
    print("  work/decisions.yaml needs a top-level 'decisions:' list"); sys.exit(1)

by_name, problems = {}, []
for d in decisions:
    if not isinstance(d, dict) or "workload" not in d:
        problems.append("every decision needs a 'workload' name"); continue
    if d["workload"] in by_name:
        problems.append(f"{d['workload']}: decided more than once"); continue
    by_name[d["workload"]] = d

ADR_TEXT = ("context", "decision", "consequences")
ok_count = 0
for w in req:
    name = w["name"]
    d = by_name.pop(name, None)
    if d is None:
        problems.append(f"{name}: no decision"); continue
    issues = []
    # ---- ADR record
    adr = d.get("adr") or {}
    for f in ("id", "title"):
        if not str(adr.get(f) or "").strip():
            issues.append(f"adr.{f} is empty")
    if adr.get("status") not in ("proposed", "accepted"):
        issues.append("adr.status must be proposed or accepted")
    for f in ADR_TEXT:
        if len(str(adr.get(f) or "").strip()) < 40:
            issues.append(f"adr.{f} needs a real explanation (40+ characters)")
    alts = adr.get("alternatives")
    dr = d.get("dr") or {}
    if not isinstance(alts, list) or not alts:
        issues.append("adr.alternatives needs at least one rejected option")
    else:
        for a in alts:
            if not isinstance(a, dict) or a.get("option") not in cat["strategies"] or a.get("option") == dr.get("strategy") \
                    or len(str(a.get("rejected_because") or "").strip()) < 15:
                issues.append("each adr.alternatives entry needs an 'option' (another strategy) and a 'rejected_because' reason")
                break
    # ---- DR choice
    st, rg = dr.get("strategy"), dr.get("region")
    if st not in cat["strategies"]:
        issues.append(f"dr.strategy '{st}' is not in the strategy catalogue")
    elif rg not in regions:
        issues.append(f"dr.region '{rg}' is not a region")
    else:
        cost, rto, rpo = dr_eval(w, st, rg)
        best = dr_candidates(w)
        if rg == w["primary_region"]:
            issues.append("the DR region can't be the primary region")
        elif regions[rg]["jurisdiction"] not in w["residency"]:
            issues.append("the DR region breaks the data-residency requirement")
        elif rto > w["rto_minutes"] or rpo > w["rpo_minutes"]:
            issues.append("the chosen strategy doesn't meet the RTO or RPO")
        elif not best or (st, rg) != (best[0][1], best[0][2]):
            issues.append("a cheaper strategy/region combination also meets the requirements")
        if num(dr.get("monthly_cost")) is None or abs(num(dr.get("monthly_cost")) - cost) > CENT / 2:
            issues.append("dr.monthly_cost doesn't match the price sheet for this choice")
        if dr.get("rto_minutes") != rto or dr.get("rpo_minutes") != rpo:
            issues.append("dr.rto_minutes / dr.rpo_minutes aren't what this strategy achieves here")
        if dr.get("within_budget") is not (cost <= D(w["dr_budget_month"])):
            issues.append("dr.within_budget is wrong for this choice")
    # ---- network
    net = d.get("network") or {}
    ev = net_eval(w, net.get("choice"))
    if ev is None:
        issues.append(f"network.choice '{net.get('choice')}' is not peering, transit_hub or private_endpoint")
    else:
        feasible, ncost = ev
        opts = sorted((c, ch) for ch in ("peering", "transit_hub", "private_endpoint")
                      for f, c in [net_eval(w, ch)] if f)
        if not feasible:
            issues.append("network.choice can't meet this workload's connectivity needs")
        elif net.get("choice") != opts[0][1]:
            issues.append("a cheaper network topology also works")
        if num(net.get("monthly_cost")) is None or abs(num(net.get("monthly_cost")) - ncost) > CENT / 2:
            issues.append("network.monthly_cost doesn't match the price sheet for this choice")
    if issues:
        problems.append(f"{name}: " + "; ".join(issues))
    else:
        ok_count += 1
for extra in by_name:
    problems.append(f"{extra}: not a workload in requirements.json")

print(f"  {ok_count} of {len(req)} workloads decided correctly")
for p in problems:
    print("  " + p)
sys.exit(0 if not problems else 1)
PY
rc=$?
[ $rc -eq 0 ] && pass "every workload has the cheapest DR strategy and topology that meet its requirements, with a complete ADR"
fail "not every decision holds up yet. Recompute the ones listed from the inputs."
