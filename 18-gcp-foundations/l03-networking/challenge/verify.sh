#!/usr/bin/env bash
# l03 verify: grades the three parts.
#   firewall.json  decision and deciding rule per flow, against answers.dat
#   ipplan.json    checked by rule: sizes, alignment, containment, overlaps (any valid plan passes)
#   vpcsc.json     decision and direction per API call, against answers.dat (count only)
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
for f in firewall.json ipplan.json vpcsc.json; do
    [ -f "$DRILL_DIR/work/$f" ] || fail "work/$f is missing. Run ./setup.sh first."
done

python3 - "$DRILL_DIR" <<'PY'
import base64, ipaddress as ip, json, math, sys, zlib
DIR = sys.argv[1]
want = json.loads(zlib.decompress(base64.b64decode(open(f"{DIR}/answers.dat").read())))
problems = []
def load(name):
    try:
        d = json.load(open(f"{DIR}/work/{name}"))
        assert isinstance(d, dict)
        return d
    except Exception as e:
        problems.append(f"work/{name} is not a JSON object: {e}")
        return {}

# --- Part A: firewall ---
fw = load("firewall.json")
wrong = []
for fid, w in want["firewall"].items():
    g = fw.get(fid) if isinstance(fw.get(fid), dict) else {}
    if str(g.get("decision", "")).lower() != w["decision"] or g.get("rule") != w["rule"]:
        wrong.append(fid)
if wrong:
    problems.append(f"firewall: {len(want['firewall']) - len(wrong)} of {len(want['firewall'])} flows right; wrong decision or deciding rule: {', '.join(wrong)}")

# --- Part B: IP plan ---
ipam = json.load(open(f"{DIR}/net/ipam.json"))
plan = load("ipplan.json")
alloc = ip.ip_network(ipam["allocated"])
used = [(ip.ip_network(u["cidr"]), u["what"]) for u in ipam["in_use"]]
mine = []
def pow2_at_least(n):
    return 1 << max(0, math.ceil(math.log2(n)))
for name, c in ipam["clusters"].items():
    p = plan.get(name) if isinstance(plan.get(name), dict) else {}
    per_node = pow2_at_least(2 * c["max_pods_per_node"])
    need = {"nodes": c["max_nodes"] + 4, "pods": c["max_nodes"] * per_node,
            "services": c["max_services"], "control_plane": 16}
    for kind, n in need.items():
        raw = p.get(kind, "")
        try:
            net = ip.ip_network(raw, strict=True)
        except ValueError as e:
            problems.append(f"ipplan {name}.{kind} = {raw!r}: not a valid network address ({e})")
            continue
        if net.version != 4 or not net.subnet_of(alloc):
            problems.append(f"ipplan {name}.{kind} = {net} is outside the allocation {alloc}")
        if kind == "control_plane" and net.prefixlen != 28:
            problems.append(f"ipplan {name}.control_plane = {net} must be a /28")
        elif net.num_addresses < n:
            problems.append(f"ipplan {name}.{kind} = {net} holds {net.num_addresses} addresses; it needs at least {n}")
        elif net.num_addresses > 2 * pow2_at_least(n):
            problems.append(f"ipplan {name}.{kind} = {net} is more than twice the size it needs; address space is finite")
        for u, what in used:
            if net.overlaps(u):
                problems.append(f"ipplan {name}.{kind} = {net} overlaps {u} ({what})")
        for other, onet in mine:
            if net.overlaps(onet):
                problems.append(f"ipplan {name}.{kind} = {net} overlaps {other} = {onet}")
        mine.append((f"{name}.{kind}", net))

# --- Part C: VPC Service Controls ---
sc = load("vpcsc.json")
right = 0
for cid, w in want["vpcsc"].items():
    g = sc.get(cid) if isinstance(sc.get(cid), dict) else {}
    ok = str(g.get("decision", "")).lower() == w["decision"]
    if ok and w["decision"] == "deny":
        ok = str(g.get("direction", "")).lower() == w["direction"]
    right += ok
if right != len(want["vpcsc"]):
    problems.append(f"vpcsc: {right} of {len(want['vpcsc'])} calls right (decision, and direction for denials)")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems:
        print(f"    - {p}", file=sys.stderr)
    sys.exit(1)
print(f"  firewall {len(want['firewall'])}/{len(want['firewall'])}, IP plan valid, VPC-SC {right}/{right}")
PY
[ $? = 0 ] || fail "the network answers aren't right yet (list above)."
pass "flows, address plan and perimeter decisions all check out."
