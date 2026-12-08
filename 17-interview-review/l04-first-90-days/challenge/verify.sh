#!/usr/bin/env bash
# l04 verify: grades work/ramp-plan.yaml against the Larkspur snapshot in snapshot/.
#   - dependency_map, unmanaged_references and orphan_modules are recomputed here from the
#     Argo CD applications, the Helm values and the Terraform, and must match exactly
#   - runbook_gaps must be the top 3 alerts without a usable runbook, ranked by incident
#     impact (recomputed from monitoring/, runbooks/ and incidents/)
#   - the 30/60/90 plan, the RFC, quick wins and on-call checklist need their fields;
#     every quick win's evidence must point at a real file in the snapshot
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (pip install pyyaml, or apt install python3-yaml)."

F="$DRILL_DIR/work/ramp-plan.yaml"
[ -f "$F" ] || fail "work/ramp-plan.yaml is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR/snapshot" "$F" <<'PY'
import glob, os, re, sys, yaml
SNAP, F = sys.argv[1], sys.argv[2]
problems = []
bad = problems.append

# ------------------------------------------------------------ the truth ----
tf = open(os.path.join(SNAP, "terraform/envs/prod/main.tf")).read()
modules = {}   # label -> (name, [module refs])
for m in re.finditer(r'^module\s+"([^"]+)"\s*\{(.*?)^\}', tf, re.S | re.M):
    body = m.group(2)
    n = re.search(r'^\s*name\s*=\s*"([^"]+)"', body, re.M)
    modules[m.group(1)] = (n.group(1) if n else None, re.findall(r"module\.(\w+)", body))
by_name = {v[0]: k for k, v in modules.items() if v[0]}

def closure(labels):
    out, todo = set(), list(labels)
    while todo:
        x = todo.pop()
        if x in out: continue
        out.add(x); todo.extend(modules[x][1])
    return out

deps, unmanaged = {}, set()
for path in sorted(glob.glob(os.path.join(SNAP, "argocd/apps/*.yaml"))):
    a = yaml.safe_load(open(path))
    app = a["metadata"]["name"]
    vals = yaml.safe_load(open(os.path.join(SNAP, "apps", app, "values.yaml")))
    names = [a["spec"]["destination"]["name"]] + [d["name"] for d in vals.get("dependencies", [])]
    direct = set()
    for n in names:
        if n in by_name: direct.add(by_name[n])
        else: unmanaged.add((app, n))
    deps[app] = closure(direct)
orphans = set(modules) - set().union(*deps.values())

def runbook_ok(url):
    if not url: return False
    p = os.path.normpath(os.path.join(SNAP, url))
    if not (p.startswith(SNAP) and os.path.isfile(p)): return False
    t = open(p).read()
    return bool(re.search(r"^##\s+Diagnose", t, re.M) and re.search(r"^##\s+Mitigate", t, re.M))
gaps = set()
for path in glob.glob(os.path.join(SNAP, "monitoring/alerts/*.yaml")):
    for g in yaml.safe_load(open(path))["groups"]:
        for r in g["rules"]:
            if not runbook_ok((r.get("annotations") or {}).get("runbook_url")):
                gaps.add(r["alert"])
impact = {a: 0 for a in gaps}
for path in glob.glob(os.path.join(SNAP, "incidents/*.md")):
    fm = yaml.safe_load(open(path).read().split("---")[1])
    for a in fm["alerts"]:
        if a in impact: impact[a] += fm["impact_minutes"]
top3 = sorted(gaps, key=lambda a: (-impact[a], a))[:3]

# --------------------------------------------------------- the answer ----
try:
    R = yaml.safe_load(open(F))
    assert isinstance(R, dict)
except Exception as e:
    print(f"work/ramp-plan.yaml is not a YAML mapping: {e}", file=sys.stderr); sys.exit(1)

dm = R.get("dependency_map")
if not isinstance(dm, dict):
    bad("dependency_map: a mapping {app: [module, ...]} is required")
else:
    if set(dm) != set(deps):
        missing, extra = sorted(set(deps) - set(dm)), sorted(set(dm) - set(deps))
        bad("dependency_map: not the set of deployed apps"
            + (f"; missing {missing}" if missing else "") + (f"; not deployed: {extra}" if extra else ""))
    wrong = [a for a in sorted(set(dm) & set(deps))
             if not (isinstance(dm[a], list) and set(map(str, dm[a])) == deps[a] and len(dm[a]) == len(deps[a]))]
    if wrong:
        bad(f"dependency_map: wrong module set for {len(wrong)} app(s): {', '.join(wrong)}")

ur = R.get("unmanaged_references")
got = set()
if isinstance(ur, list):
    for x in ur:
        if isinstance(x, dict): got.add((str(x.get("app")), str(x.get("name"))))
if not isinstance(ur, list) or got != unmanaged or len(ur) != len(unmanaged):
    bad("unmanaged_references: not the set of dependencies no Terraform module creates ({app, name} each)")

om = R.get("orphan_modules")
if not (isinstance(om, list) and set(map(str, om)) == orphans and len(om) == len(orphans)):
    bad("orphan_modules: not the set of module instances no deployed app depends on")

rg = R.get("runbook_gaps")
if not (isinstance(rg, list) and [str(x) for x in rg] == top3):
    if isinstance(rg, list) and set(map(str, rg)) == set(top3):
        bad("runbook_gaps: the right alerts, in the wrong order")
    else:
        bad("runbook_gaps: not the top 3 alerts without a usable runbook, ranked by incident impact")

strs = lambda v, n: isinstance(v, list) and len([x for x in v if isinstance(x, str) and x.strip()]) >= n
plan = R.get("plan")
if not isinstance(plan, dict):
    bad("plan: a mapping with days_30, days_60, days_90 is required")
else:
    for ph in ("days_30", "days_60", "days_90"):
        p = plan.get(ph)
        if not isinstance(p, dict):
            bad(f"plan.{ph}: missing"); continue
        if not strs(p.get("goals"), 2): bad(f"plan.{ph}.goals: at least 2")
        if not strs(p.get("deliverables"), 1): bad(f"plan.{ph}.deliverables: at least 1")
        if not strs(p.get("measures"), 1): bad(f"plan.{ph}.measures: at least 1 way you'll know it worked")
rfc = R.get("rfc")
if not (isinstance(rfc, dict) and all(isinstance(rfc.get(k), str) and rfc[k].strip() for k in ("title", "problem"))
        and rfc.get("due") in ("days_60", "days_90")):
    bad("rfc: needs title, problem, and due (days_60 or days_90)")
qw = R.get("quick_wins")
if not (isinstance(qw, list) and len(qw) >= 2):
    bad("quick_wins: at least 2")
else:
    for i, w in enumerate(qw):
        if not (isinstance(w, dict) and isinstance(w.get("summary"), str) and w["summary"].strip()):
            bad(f"quick_wins[{i}]: needs a summary"); continue
        ev = str(w.get("evidence", ""))
        m = re.fullmatch(r"([A-Za-z0-9_./-]+?)(?::(\d+))?", ev)
        p = os.path.normpath(os.path.join(SNAP, m.group(1))) if m else ""
        if not (m and p.startswith(SNAP) and os.path.isfile(p)):
            bad(f"quick_wins[{i}]: evidence {ev!r} is not a file in snapshot/ (path relative to snapshot/, optional :line)")
        elif m.group(2) and not (1 <= int(m.group(2)) <= sum(1 for _ in open(p))):
            bad(f"quick_wins[{i}]: evidence {ev!r}: no such line")
if not strs(R.get("oncall_readiness"), 5):
    bad("oncall_readiness: at least 5 checklist items")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems: print(f"  - {p}", file=sys.stderr)
    sys.exit(1)
PY
rc=$?
[ $rc = 0 ] || fail "work/ramp-plan.yaml does not meet the contract (list above)."
pass "your map matches the system, the runbook gaps are the ones that hurt, and the plan has what it needs."
