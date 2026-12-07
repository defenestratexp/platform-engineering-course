#!/usr/bin/env bash
# l04 verify, offline.
#   A: renders work/applicationset.yaml against the Argo CD clusters in
#      fleet.json the way the ApplicationSet controller's cluster generator
#      would (label selectors, Go templates with the given options), then checks
#      the generated Applications and which RollingSync step each lands in.
#   B: checks work/fleet-plan.json: failover targets against data residency and
#      capacity, and the cost answers (salted digests only).
# The template model supports what this lesson uses: {{.path.to.value}},
# {{index .map "key"}}, and the missingkey option. Anything else is reported
# as unsupported, so keep templates simple.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "Python's yaml module is missing (pip install pyyaml, or apt install python3-yaml)."
[ -d "$DRILL_DIR/work" ] || fail "work/ is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" <<'PY'
import hashlib, json, os, re, sys
import yaml

root = sys.argv[1]
fleet = json.load(open(os.path.join(root, "fleet.json")))
problems = []
def bad(m): problems.append(m)

# ------------------------------------------------------------ part A ----
try:
    aset = yaml.safe_load(open(os.path.join(root, "work", "applicationset.yaml")))
except (OSError, yaml.YAMLError) as e:
    print(f"  cannot read work/applicationset.yaml: {e}"); sys.exit(1)
spec = (aset or {}).get("spec") or {}
go = spec.get("goTemplate") is True
missing_error = "missingkey=error" in (spec.get("goTemplateOptions") or [])

class TplError(Exception):
    pass

def lookup(params, dotted):
    cur = params
    for part in [p for p in dotted.split(".") if p]:
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        elif missing_error:
            raise TplError(f'map has no entry for key "{part}"')
        else:
            return "<no value>"
    return cur

def render_str(s, params):
    if not isinstance(s, str) or "{{" not in s:
        return s
    if not go:
        raise TplError("this model expects goTemplate: true (the fleet uses Go templates everywhere)")
    def one(m):
        expr = m.group(1).strip()
        mi = re.fullmatch(r'index\s+(\.[\w.]*)\s+"([^"]+)"', expr)
        if mi:
            base = lookup(params, mi.group(1))
            if isinstance(base, dict) and mi.group(2) in base:
                return str(base[mi.group(2)])
            if missing_error:
                raise TplError(f'map has no entry for key "{mi.group(2)}"')
            return "<no value>"
        if re.fullmatch(r"\.[\w.]*", expr):
            v = lookup(params, expr)
            if isinstance(v, (dict, list)):
                raise TplError(f"{expr} is not a string")
            return str(v)
        word = expr.split()[0].split(".")[0] if expr else ""
        if re.fullmatch(r"[A-Za-z_]\w*", word or "-"):
            raise TplError(f'function "{word}" not defined')
        raise TplError(f"unsupported template expression: {{{{{expr}}}}}")
    return re.sub(r"\{\{(.*?)\}\}", one, s)

def render(obj, params):
    if isinstance(obj, dict):
        return {render_str(k, params): render(v, params) for k, v in obj.items()}
    if isinstance(obj, list):
        return [render(v, params) for v in obj]
    return render_str(obj, params)

def selects(sel, labels):
    if sel is None:
        return True
    for k, v in (sel.get("matchLabels") or {}).items():
        if labels.get(k) != v:
            return False
    for e in sel.get("matchExpressions") or []:
        k, op, vals = e.get("key"), e.get("operator"), e.get("values") or []
        if op == "In" and labels.get(k) not in vals: return False
        if op == "NotIn" and labels.get(k) in vals: return False
        if op == "Exists" and k not in labels: return False
        if op == "DoesNotExist" and k in labels: return False
    return True

gens = spec.get("generators") or []
if len(gens) != 1 or "clusters" not in gens[0]:
    print("  this lab expects exactly one generator, a clusters generator."); sys.exit(1)
cgen = gens[0]["clusters"] or {}
clusters = fleet["argocdClusters"]["clusters"]
matched = [c for c in clusters if selects(cgen.get("selector"), c["labels"])]
apps = []
template = spec.get("template") or {}
for c in matched:
    params = {"name": c["name"], "nameNormalized": c["name"], "server": c["server"],
              "metadata": {"labels": c["labels"], "annotations": {}},
              "values": cgen.get("values") or {}}
    params["values"] = {k: (render_str(v, params) if isinstance(v, str) else v) for k, v in params["values"].items()}
    try:
        apps.append((c, render(template, params)))
    except TplError as e:
        print(f"  template error for cluster {c['name']}: {e}")
        print("  (the controller stops generating Applications for the whole ApplicationSet on this error)")
        sys.exit(1)

want = {c["name"] for c in clusters if c["labels"].get("env") in ("staging", "prod")}
got = {c["name"] for c, _ in apps}
if got - want:
    bad(f"the generator also selects clusters checkout must never run on: {', '.join(sorted(got - want))}.")
if want - got:
    bad(f"{len(want - got)} of the {len(want)} staging/prod clusters get no Application.")

names = [a.get("metadata", {}).get("name") for _, a in apps]
dups = {n for n in names if names.count(n) > 1}
if dups:
    bad(f"generated Application names collide ({', '.join(sorted(map(str, dups)))}): the controller refuses to create duplicates, so most clusters get nothing.")
paths = set(fleet["configRepo"]["paths"])
for c, a in apps:
    sp, dst = a.get("spec") or {}, (a.get("spec") or {}).get("destination") or {}
    if dst.get("server", None) not in (None, c["server"]) or (dst.get("name") not in (None, c["name"])) \
            or (dst.get("server") is None and dst.get("name") is None):
        bad(f"the Application for {c['name']} deploys to a different cluster than the one it was generated for.")
    if dst.get("namespace") != "checkout":
        bad(f"the Application for {c['name']} doesn't deploy into namespace checkout.")
    src = sp.get("source") or {}
    if src.get("repoURL") != fleet["configRepo"]["repoURL"]:
        bad(f"the Application for {c['name']} points at the wrong repository.")
    exp = f"apps/checkout/overlays/{c['labels'].get('env')}/{c['labels'].get('region')}"
    if src.get("path") not in paths:
        bad(f"the Application for {c['name']} uses a path that doesn't exist in the repo ({src.get('path')}).")
    elif src.get("path") != exp:
        bad(f"the Application for {c['name']} uses another cluster's overlay ({src.get('path')}).")
    auto = ((sp.get("syncPolicy") or {}).get("automated"))
    if auto:
        bad(f"the Application for {c['name']} has automated sync: RollingSync turns it off and logs a warning; remove it so the spec says what actually happens.")

# RollingSync: which step does each Application land in? (first matching step)
strat = spec.get("strategy") or {}
steps = ((strat.get("rollingSync") or {}).get("steps") or []) if strat.get("type") == "RollingSync" else None
if steps is None:
    bad("no RollingSync strategy: every cluster would sync at once.")
else:
    traffic = {k: v for k, v in fleet["checkoutTraffic"].items() if not k.startswith("_")}
    canary = min(traffic, key=lambda k: traffic[k]["peakRps"])
    stage_of = {}
    for c, a in apps:
        labels = (a.get("metadata") or {}).get("labels") or {}
        hits = [i for i, st in enumerate(steps)
                if selects({"matchExpressions": st.get("matchExpressions") or []}, labels)]
        if len(hits) > 1:
            bad(f"the Application for {c['name']} matches more than one RollingSync step; Argo CD doesn't define which one wins, so make the steps disjoint.")
        if hits:
            stage_of[c["name"]] = hits[0]
    unplaced = [n for n in got & want if n not in stage_of]
    if unplaced:
        bad(f"{len(unplaced)} Application(s) match no RollingSync step and would never be synced by the rollout.")
    if stage_of and len(steps) >= 3:
        staging = {n for n in want if n.startswith("gke-staging")}
        first = {n for n, s in stage_of.items() if s == 0}
        second = {n for n, s in stage_of.items() if s == 1}
        if first != staging:
            bad("step 1 must be exactly the staging clusters.")
        if second != {canary}:
            bad("step 2 must be exactly one prod cluster: the canary the team's rule picks (see README).")
        later = {n for n, s in stage_of.items() if s >= 2}
        if later != (want - staging - {canary}):
            bad("the remaining prod clusters must come after the canary.")
    elif stage_of:
        bad("the rollout needs at least three steps: staging, a canary, the rest of prod.")

# ------------------------------------------------------------ part B ----
try:
    plan = json.load(open(os.path.join(root, "work", "fleet-plan.json")))
except (OSError, ValueError) as e:
    print(f"  cannot read work/fleet-plan.json: {e}"); sys.exit(1)
traffic = {k: v for k, v in fleet["checkoutTraffic"].items() if not k.startswith("_")}
res = {c["name"]: c["labels"].get("residency") for c in clusters}
fo = plan.get("failover") or {}
for src, t in traffic.items():
    dst = fo.get(src)
    if dst not in traffic or dst == src:
        bad(f"failover.{src}: must name another prod cluster.")
        continue
    if res[dst] not in fleet["dataResidency"][res[src]]:
        bad(f"failover.{src}: {src}'s users may not be served from {dst} (data residency).")
        continue
    if traffic[dst]["maxRps"] - traffic[dst]["peakRps"] < traffic[src]["peakRps"]:
        bad(f"failover.{src}: {dst} can't absorb {src}'s peak on top of its own.")

spot = plan.get("spot_eligible_pools")
key = ",".join(sorted(spot)) if isinstance(spot, list) else ""
if hashlib.sha256(f"m09-l04:spot:{key}".encode()).hexdigest() != \
        "60d8801a18d3bcf1bfcf52910cfe5ed5a9538f8578672b0f17b2c0ed0bb7e7d8":
    bad("spot_eligible_pools: not the right set of pools.")
cv = plan.get("commit_vcpus")
if hashlib.sha256(f"m09-l04:commit:{cv}".encode()).hexdigest() != \
        "e2025c9029827d3c1f62a0cfdc490b0155af0a700b1a09e33a184b3e2691e6b4":
    bad("commit_vcpus: not the level the team's rule gives (see README).")

for p in dict.fromkeys(problems):
    print("  " + p)
sys.exit(1 if problems else 0)
PY
rc=$?
[ $rc -eq 0 ] && pass "the ApplicationSet rolls out staging → canary → prod to the right clusters, and the fleet plan holds"
fail "the rollout or the fleet plan needs work."
