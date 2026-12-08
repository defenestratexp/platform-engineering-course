#!/usr/bin/env bash
# l04 verify: grades work/review.json, an architecture review of the Kestrel platform in
# pack/.
#   1. findings: each anti-pattern ID is checked against salted hashes of the ones the
#      pack actually shows (answers.sha), and each finding's evidence pointers must exist
#      and, for a correct finding, point at a line that shows it. Findings the pack does
#      not support cost a point each.
#   2. cost: waste by team, the total and the idle workloads are recomputed here from
#      pack/metrics/ and pack/manifests/namespaces.yaml with the rules in README.md.
#   3. the debt register has the required shape.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

F="$DRILL_DIR/work/review.json"
[ -f "$F" ] || fail "work/review.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" "$F" <<'PY'
import csv, datetime as dt, hashlib, json, os, re, sys

DIR, F = sys.argv[1], sys.argv[2]
PACK = os.path.join(DIR, "pack")
SALT = "m15-l04-kestrel"
NEED = 7
problems = []
def bad(m): problems.append(m)
h = lambda s: hashlib.sha256(f"{SALT}|{s}".encode()).hexdigest()
ids_ok, ev_ok = set(), set()
for line in open(os.path.join(DIR, "answers.sha")):
    k, v = line.split()
    (ids_ok if k == "id" else ev_ok).add(v)
TAXONOMY = {f"AP-{i:02d}" for i in range(1, 17)}

try:
    R = json.load(open(F))
    assert isinstance(R, dict)
except Exception as e:
    print(f"work/review.json is not a JSON object: {e}", file=sys.stderr); sys.exit(1)

# ------------------------------------------------------------- findings ----
files = {}
for root, _, names in os.walk(PACK):
    for n in names:
        p = os.path.relpath(os.path.join(root, n), PACK)
        files[p] = sum(1 for _ in open(os.path.join(root, n)))

def lines_of(ptr):
    m = re.fullmatch(r"([A-Za-z0-9_./-]+):(\d+)(?:-(\d+))?", ptr if isinstance(ptr, str) else "")
    if not m: return None, f"{ptr!r} is not <file>:<line> or <file>:<start>-<end>"
    f, a = m.group(1), int(m.group(2))
    b = int(m.group(3) or a)
    if f not in files: return None, f"{ptr}: no such file in pack/ (paths are relative to pack/)"
    if not (1 <= a <= b <= files[f]): return None, f"{ptr}: lines out of range ({f} has {files[f]} lines)"
    if b - a > 10: return None, f"{ptr}: a range may span at most 11 lines; point at the evidence, not the file"
    return [(f, n) for n in range(a, b + 1)], None

fs = R.get("findings")
supported = false_pos = unsupported = 0
if not (isinstance(fs, list) and fs):
    bad("findings: a non-empty list is required")
    fs = []
seen = set()
for i, x in enumerate(fs):
    if not isinstance(x, dict):
        bad(f"findings[{i}]: must be an object"); continue
    fid = x.get("id")
    if fid not in TAXONOMY:
        bad(f"findings[{i}]: id {fid!r} is not in pack/taxonomy.md"); continue
    if fid in seen:
        bad(f"findings: {fid} appears twice; one finding per anti-pattern, with all its evidence"); continue
    seen.add(fid)
    if x.get("severity") not in ("high", "medium", "low"):
        bad(f"{fid}: severity must be high, medium or low")
    if not (isinstance(x.get("recommendation"), str) and len(x["recommendation"].strip()) >= 10):
        bad(f"{fid}: a recommendation (10+ characters) is required")
    ev = x.get("evidence")
    if not (isinstance(ev, list) and ev):
        bad(f"{fid}: at least one evidence pointer is required"); continue
    hit = False
    for ptr in ev:
        ls, err = lines_of(ptr)
        if err:
            bad(f"{fid}: evidence {err}"); continue
        if any(h(f"{fid}|{f}|{n}") in ev_ok for f, n in ls):
            hit = True
    if h(fid) in ids_ok:
        if hit: supported += 1
        else: unsupported += 1
    else:
        false_pos += 1
score = supported - false_pos
if score < NEED:
    msg = (f"findings: {supported} supported finding(s), {false_pos} the pack does not support"
           + (f", and {unsupported} naming a real anti-pattern whose evidence points elsewhere" if unsupported else "")
           + f". Needed: supported minus not-supported-by-the-pack of at least {NEED}.")
    bad(msg)

# ----------------------------------------------------------------- cost ----
team_of = {}
for block in open(os.path.join(PACK, "manifests/namespaces.yaml")).read().split("\n---"):
    n = re.search(r"^\s+name:\s*(\S+)", block, re.M)
    t = re.search(r"platform\.example\.dev/team:\s*(\S+)", block)
    if n: team_of[n.group(1)] = t.group(1) if t else None
pricing = json.load(open(os.path.join(PACK, "metrics/pricing.json")))
H = pricing["hours_per_month"]
waste, idle = {}, set()
for r in csv.DictReader(open(os.path.join(PACK, "metrics/usage.csv"))):
    p = pricing["node_pools"][r["node_pool"]]
    pc, pm = p["vcpu_hour"] * (1 - p["committed_use_discount"]), p["gib_hour"] * (1 - p["committed_use_discount"])
    n = int(r["replicas"])
    cr, cu, mr, mu = (float(r[k]) for k in ("cpu_request_cores", "cpu_p95_cores", "mem_request_gib", "mem_p95_gib"))
    if r["env"] != "prod" and int(r["requests_30d"]) == 0:
        idle.add(f"{r['namespace']}/{r['workload']}")
        wc, wm = cr * n, mr * n
    else:
        wc, wm = max(0.0, cr - 1.2 * cu) * n, max(0.0, mr - 1.2 * mu) * n
    team = team_of.get(r["namespace"]) or "unallocated"
    waste[team] = waste.get(team, 0.0) + (wc * pc + wm * pm) * H
total = sum(waste.values())
c = R.get("cost")
num = lambda v: isinstance(v, (int, float)) and not isinstance(v, bool)
close = lambda g, w: num(g) and abs(g - w) <= max(1.0, 0.01 * abs(w))
if not isinstance(c, dict):
    bad("cost: an object is required")
else:
    by = c.get("waste_usd_by_team")
    if not isinstance(by, dict):
        bad("cost.waste_usd_by_team: an object {team: dollars} is required")
    else:
        for t in sorted(set(by) | set(waste)):
            g, w = by.get(t, 0), waste.get(t, 0.0)
            if not close(g, w):
                bad(f"cost.waste_usd_by_team.{t} = {g}: does not match the usage data (within $1 or 1%)")
    if not close(c.get("total_waste_usd"), total):
        bad("cost.total_waste_usd: does not match the usage data (within $1 or 1%)")
    il = c.get("idle_workloads")
    if not (isinstance(il, list) and set(il) == idle and len(il) == len(idle)):
        bad("cost.idle_workloads: not the set of idle workloads (namespace/workload) the rules define")

# ------------------------------------------------------------- debt ----
dr = R.get("debt_register")
if not (isinstance(dr, list) and len(dr) >= 2):
    bad("debt_register: at least 2 entries")
else:
    for i, d in enumerate(dr):
        if not (isinstance(d, dict) and isinstance(d.get("item"), str) and d["item"].strip()):
            bad(f"debt_register[{i}]: needs item"); continue
        if d.get("decision") not in ("pay-now", "schedule", "accept"):
            bad(f"debt_register[{i}]: decision must be pay-now, schedule or accept")
        if not (num(d.get("interest_hours_per_month")) and d["interest_hours_per_month"] >= 0):
            bad(f"debt_register[{i}]: interest_hours_per_month must be a number >= 0")
        try:
            if dt.date.fromisoformat(d.get("revisit_by", "")) <= dt.date(2026, 10, 1):
                bad(f"debt_register[{i}]: revisit_by must be after 2026-10-01")
        except (TypeError, ValueError):
            bad(f"debt_register[{i}]: revisit_by must be a YYYY-MM-DD date")
    if not any(isinstance(d, dict) and d.get("decision") == "accept" for d in dr):
        bad("debt_register: at least one item must be debt you deliberately accept, with a date to revisit it")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems[:40]: print(f"  - {p}", file=sys.stderr)
    sys.exit(1)
print(f"  findings: {supported} supported, {false_pos} not supported by the pack")
PY
rc=$?
[ $rc = 0 ] || fail "work/review.json does not meet the contract (list above)."
pass "the review names what the pack shows, with evidence, and the cost analysis matches the data."
