#!/usr/bin/env bash
# l01 verify: sends a few thousand access requests (every combination of user, resource,
# action, authentication state, device posture and network location below) through the
# PDP with work/policy.toml, and compares each decision with the access contract in
# README.md. It only looks at decisions, never at how the rules are written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import tomllib' 2>/dev/null || unrunnable "python3 is older than 3.11 (no tomllib)."
POLICY="$DRILL_DIR/work/policy.toml"
[ -f "$POLICY" ] || unrunnable "work/policy.toml is missing. Run ./setup.sh first."
out=$(python3 -I "$DRILL_DIR/pdp.py" --policy "$POLICY" --check 2>&1) || fail "the PDP rejects the policy: $out"

python3 -I - "$DRILL_DIR/pdp.py" "$POLICY" <<'PY' || exit 1
import itertools, json, subprocess, sys

USERS = {
    "alice": ["employees"],
    "fiona": ["employees", "finance"],
    "paul":  ["employees", "finance", "payroll-admins"],
    "eve":   ["finance"],
    "carl":  ["contractors"],
    "sam":   ["employees", "sre"],
    "sue":   ["employees", "finance", "payroll-admins", "sre", "suspended"],
    "nick":  [],
}
# (mfa, minutes since authentication, managed device, days since OS patches, disk encrypted)
CONTEXTS = {
    "fresh":          (True, 10, True, 5, True),
    "fresh-no-mfa":   (False, 10, True, 5, True),
    "auth-14m":       (True, 14, True, 5, True),
    "auth-20m":       (True, 20, True, 5, True),
    "auth-55m":       (True, 55, True, 5, True),
    "auth-90m":       (True, 90, True, 5, True),
    "auth-11h":       (True, 660, True, 5, True),
    "auth-13h":       (True, 780, True, 5, True),
    "unmanaged":      (True, 10, False, 5, True),
    "unmanaged-old":  (True, 10, False, 200, False),
    "patches-13d":    (True, 10, True, 13, True),
    "patches-20d":    (True, 10, True, 20, True),
    "patches-40d":    (True, 10, True, 40, True),
    "no-disk-crypto": (True, 10, True, 5, False),
    "everything-bad": (False, 5000, False, 400, False),
}
REQUESTS = [("wiki", "read"), ("wiki", "write"), ("payroll", "read"), ("payroll", "write"),
            ("deploy", "run"), ("deploy", "delete"), ("hr-records", "read")]
NETWORKS = {"office/VPN": "10.20.30.40", "home": "203.0.113.7", "cafe": "198.51.100.23"}

def expected(groups, ctx, resource, action):
    mfa, age, managed, patch, enc = ctx
    g = set(groups)
    if "suspended" in g:
        return "deny"
    healthy = managed and patch <= 30 and enc
    if resource == "wiki" and action == "read":
        if "employees" in g and mfa and age <= 720:
            return "allow"
        if "contractors" in g and mfa and age <= 720 and managed:
            return "allow"
    if resource == "wiki" and action == "write":
        if "employees" in g and mfa and age <= 720 and managed:
            return "allow"
    if resource == "payroll" and action == "read":
        if "finance" in g and mfa and age <= 60 and healthy:
            return "allow"
    if resource == "payroll" and action == "write":
        if "payroll-admins" in g and mfa and age <= 15 and healthy:
            return "allow"
    if resource == "deploy" and action == "run":
        if "sre" in g and mfa and age <= 60 and managed and patch <= 14:
            return "allow"
    return "deny"

cases, reqs = {}, []
for (u, groups), (cname, ctx), (res, act), (nname, ip) in itertools.product(
        USERS.items(), CONTEXTS.items(), REQUESTS, NETWORKS.items()):
    rid = f"{u}|{cname}|{res}:{act}|{nname}"
    mfa, age, managed, patch, enc = ctx
    reqs.append(json.dumps({"id": rid,
        "subject": {"user": u, "groups": groups, "mfa": mfa, "auth_age_min": age},
        "device": {"managed": managed, "patch_age_days": patch, "disk_encrypted": enc},
        "network": {"source_ip": ip}, "resource": res, "action": act}))
    cases[rid] = expected(groups, ctx, res, act)

p = subprocess.run([sys.executable, "-I", sys.argv[1], "--policy", sys.argv[2], "--batch"],
                   input="\n".join(reqs), capture_output=True, text=True)
if p.returncode != 0:
    print(f"FAIL: the PDP crashed: {p.stderr.strip()[:300]}", file=sys.stderr); sys.exit(1)
got = {}
for line in p.stdout.splitlines():
    d = json.loads(line); got[d["id"]] = (d["decision"], d["rules"])

wrong = [(rid, want, got.get(rid, ("missing", []))) for rid, want in cases.items()
         if got.get(rid, ("missing",))[0] != want]
if not wrong:
    print(f"  {len(cases)} decisions checked")
    sys.exit(0)

# Group the failures so the output points at causes, not 500 lines.
net_dependent = set()
by_net = {}
for rid in cases:
    key = rid.rsplit("|", 1)[0]
    by_net.setdefault(key, set()).add(got.get(rid, ("missing",))[0])
for key, decisions in by_net.items():
    if len(decisions) > 1:
        net_dependent.add(key)
too_open = [w for w in wrong if w[1] == "deny"]
too_closed = [w for w in wrong if w[1] == "allow"]
print(f"  {len(wrong)} of {len(cases)} decisions are wrong "
      f"({len(too_open)} allowed that should be denied, {len(too_closed)} denied that should be allowed).", file=sys.stderr)
if net_dependent:
    print(f"  {len(net_dependent)} identical requests get different answers depending only on the network they come from.", file=sys.stderr)
def show(title, items):
    if not items:
        return
    print(f"  {title} (first 6; id = user|context|resource:action|network):", file=sys.stderr)
    for rid, want, (dec, rules) in items[:6]:
        print(f"    - {rid}: got {dec} via {', '.join(rules)}; want {want}", file=sys.stderr)
show("allowed, should be denied", too_open)
show("denied, should be allowed", too_closed)
print("FAIL: the policy doesn't match the access contract.", file=sys.stderr)
sys.exit(1)
PY
pass "every decision matches the access contract, and none depends on where the request comes from"
