#!/usr/bin/env bash
# l05 verify, offline.
#   Part 1: grades work/answers.txt. Every answer is compared with a salted
#           SHA-256 digest of the expected value; only per-area counts are
#           reported (max pods, subnet IPs, access, Karpenter), never which
#           scenario is wrong.
#   Part 2: runs work/upgrade-plan.json step by step against the cluster,
#           node groups, add-ons and insights in scenarios/U01, the way the
#           change would play out, and stops at the first step that the rules
#           (README.md) would refuse. Any plan that follows the rules and ends
#           on the target passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
[ -d "$DRILL_DIR/work" ] || fail "work/ is missing. Run ./setup.sh first."

EXPECTED='
N01 current 2b18e2b9debef33f1f70de94bccef02fc9a63e54dcbc35de0fe400d390f3292b
N01 prefix 0f50136af6badab6ffafaa3a71ebe7ea579cdb1b217b4d5232a39b57d6dddeba
N02 current 77e9402baeb88679b12824e1bff6b1c4b088762d1e8a94381911236e91eeae9a
N02 prefix 1cd318304a30080fd4aeb8dad784f955fdbb723f2b890f4d13abec9ac956ba2f
N03 current 2834e957affa73806ac3adf8e8987234f18685ee4f3185a16e5ed26b6a26d4e2
N03 prefix ac0bad5c37460cf6f57f11286bdeb98f71b04c0bc17fdcced2c8867a7d611970
N04 pending 64c1c9ea4ba0c934f4f2469851eb0256a904824526e1483b83b2782d6cb9e36e
N05 stuck cd4a93f393efe887ad07c415f429fa068bf46833de693500b607008608afac75
N05 maxpods a408c90d52786ee995eb9c23fd6492fc0d627d15a37510ff7c5d5311a259204c
I01 per_node 31c96bf72f6d46d4aed690019d59aff42d7d1eb234aa553878957327002ff833
I01 subnet 279a0bcd854844a57a458bed618ff2a13f230ebc2cabef54c1e93967833cfda9
I01 short 5ac7257e99f2f009fbdd2fd3c6cc20375d871de9afca12ca8af61efebaf7b5f8
I02 per_node ff7de8a2b40f074b2dd1fdfbce6315a8308c63b25a2674d50012574e80455d20
I02 subnet 2d79989aa6b3ba7ad5fe2852f15e56d5f78c9143563457593ef90dc452f6c6ad
I02 short 6bc60213a9042747987f9cc6c631d7dd01d6334d964f821ba143efe295eb42a6
I03 blocks 230273389ec2336ed696a77ce5bd876db3746009ebaaa129012fcc5a4a7d066c
I03 fits d1e4e047fd394bed3c74786871cb5cd021d88c1a426196329402919175c4eea5
A01 code 50c31b843399c3706170ae0600d7f86cfcdec3b724659f6c87a4720c098c7bb6
A02 code f3d4fd2119660e33123a277483c3013ef6253657be180e8c10c205bb09ca2742
A03 code b357b0e7989a70fd81e18c42824e2323144d03f8bc93c5b4c173427b6d3e292e
A04 code c8e96463bb608d2769b739af8732f0a3ea2649a4012801da58d3bb8c980bc749
K01 pool a8e7eee18031dbee5f5fd30e6ea7ba1d827f419dcbcec2950c4162f6711e08e8
K01 code 35dddffb26049adc49cdf7c46710520dc3a6d7025a0be8f164e4ab22895db8ca
K02 pool 955e61711bec85de96f8aa7a7f11875cd31b2849d7a95ff3f0dac758d0a07d4b
K02 code ffa4727575e3bd366b3bdb0a77f4f5169c04b12eddf38308532d0343af86b15a
K03 pool 61deaefa94bff1cb74d72b56a7c91c86907f3c751606fb9b287253b2be2a6f18
K03 code 6507a40b7f8a7b06c72fc3ee782deccf2890e34769c5c89fcded1327bfae11a4
K04 pool fd5e7c2fdfb07e0c7bcc4c3557a3f7007389cf7f271b2bc63ccae6b3e3a77ac0
K04 code adc43e90e13a9c67ae071c4fe32a5168908d9360214e10bdb7409dd93f2d7ec3
K05 pool 1623bc28380be2ccc938bdab895e283b85409028eb66e4db4e53bd0f32cb76ee
K05 code 52985c948c0fafea8f2ea54ec09735716c825c222f3352cedb3a570df9853dcb
K06 pool 2e16bb761eccffca3740935cec91bd71d2640c05c4773ba433370e02ca1f7de3
K06 code 338bf87622326676bd70c64e7529eb98eef81860a11512674fe3214c46de7152
'
export EXPECTED
python3 - "$DRILL_DIR" <<'PY'
import hashlib, json, os, re, sys

SALT = "m09-l05"
root = sys.argv[1]
work = os.path.join(root, "work")
problems = []

# ------------------------------------------------------------ part 1 ----
AREAS = {"N": "max pods", "I": "subnet IPs", "A": "access", "K": "Karpenter"}
CODES = {
    "A": {"AUTH_MODE", "NO_ENTRY_FOR_PRINCIPAL", "RBAC_GROUP_MISMATCH", "NO_RBAC_BINDING",
          "POLICY_SCOPE", "POLICY_TOO_NARROW"},
    "K": {"WHEN_EMPTY", "CONSOLIDATE_NEVER", "BUDGET_BLOCKS", "DO_NOT_DISRUPT", "PDB_BLOCKS",
          "SPOT_ALLOWED", "SPOT_MISSING", "LIMITS_REACHED"},
}
want = {}
for line in os.environ["EXPECTED"].split("\n"):
    if line.strip():
        sid, key, dig = line.split()
        want.setdefault(sid, {})[key] = dig


def norm(key, v):
    v = v.strip().lower()
    if key in ("current", "prefix", "pending", "stuck", "maxpods", "per_node", "short", "blocks"):
        if not re.fullmatch(r"\d+", v):
            raise ValueError(f"{key} must be a whole number")
        return str(int(v))
    return v


given = {}
try:
    lines = open(os.path.join(work, "answers.txt")).read().splitlines()
except OSError:
    print("  work/answers.txt is missing"); sys.exit(1)
for n, raw in enumerate(lines, 1):
    line = raw.split("#", 1)[0].strip()
    if not line:
        continue
    parts = line.split()
    sid = parts[0]
    if sid not in want:
        problems.append(f"line {n}: unknown scenario '{sid}'"); continue
    if sid in given:
        problems.append(f"{sid} is answered more than once"); continue
    kv = {}
    for p in parts[1:]:
        if "=" not in p:
            problems.append(f"{sid}: '{p}' is not KEY=VALUE"); continue
        k, v = p.split("=", 1)
        kv[k] = v
    given[sid] = kv

wrong = {a: 0 for a in AREAS}
total = {a: 0 for a in AREAS}
unanswered = []
for sid, keys in want.items():
    area = sid[0]
    total[area] += 1
    kv = given.get(sid, {})
    if any(not kv.get(k) for k in keys):
        unanswered.append(sid); continue
    extra = set(kv) - set(keys)
    if extra:
        problems.append(f"{sid}: unexpected key(s) {', '.join(sorted(extra))}; this scenario asks for {', '.join(keys)}")
        continue
    ok = True
    for k, dig in keys.items():
        try:
            v = norm(k, kv[k])
        except ValueError as e:
            problems.append(f"{sid}: {e}"); ok = None; break
        if k == "code" and v.upper() not in CODES[area]:
            problems.append(f"{sid}: '{kv[k]}' is not one of the {AREAS[area]} codes"); ok = None; break
        if hashlib.sha256(f"{SALT}:{sid}:{k}:{v}".encode()).hexdigest() != dig:
            ok = False
    if ok is False:
        wrong[area] += 1
if unanswered:
    problems.append("no complete answer yet for: " + " ".join(unanswered))
for a, name in AREAS.items():
    print(f"  {name}: {wrong[a]} of {total[a]} scenarios wrong")

# ------------------------------------------------------------ part 2 ----
U = os.path.join(root, "scenarios", "U01")
tk = json.load(open(os.path.join(U, "ticket.json")))
target, skew = tk["target"], tk["maxNodeSkew"]
cp = json.load(open(os.path.join(U, "cluster.json")))["cluster"]["version"]
ngs = {n["nodegroupName"]: n["version"] for n in json.load(open(os.path.join(U, "nodegroups.json")))["nodegroups"]}
addons = {a["addonName"]: a["addonVersion"] for a in json.load(open(os.path.join(U, "addons.json")))["addons"]}
compat = {}
for a in json.load(open(os.path.join(U, "addon-versions.json")))["addons"]:
    for v in a["addonVersions"]:
        compat[(a["addonName"], v["addonVersion"])] = {c["clusterVersion"] for c in v["compatibilities"]}
open_insights = {i["id"]: i["kubernetesVersion"] for i in json.load(open(os.path.join(U, "insights.json")))["insights"]
                 if i["insightStatus"]["status"] != "PASSING"}


def minor(v):
    m = re.fullmatch(r"1\.(\d+)", str(v))
    if not m:
        raise ValueError(f"'{v}' is not a Kubernetes minor version like 1.32")
    return int(m.group(1))


plan_ok = True
try:
    plan = json.load(open(os.path.join(work, "upgrade-plan.json")))
    steps = plan["steps"]
    if not isinstance(steps, list) or not steps:
        raise ValueError("steps is empty")
except (OSError, ValueError, KeyError, TypeError) as e:
    print(f"  upgrade plan: cannot read work/upgrade-plan.json ({e})")
    steps, plan_ok = [], False


def refuse(i, msg):
    global plan_ok
    print(f"  upgrade plan: step {i} would be refused or would break the rules: {msg}")
    plan_ok = False


for i, s in enumerate(steps, 1):
    if not plan_ok:
        break
    try:
        act = s.get("action")
        if act == "resolve-insight":
            if s.get("id") not in open_insights:
                refuse(i, f"there is no open (non-PASSING) insight with id {s.get('id')}"); break
            del open_insights[s["id"]]
        elif act == "update-addon":
            name, ver = s.get("addon"), s.get("version")
            if name not in addons:
                refuse(i, f"add-on '{name}' is not installed on this cluster"); break
            if (name, ver) not in compat:
                refuse(i, f"{name} has no version '{ver}'"); break
            if cp not in compat[(name, ver)]:
                refuse(i, f"{name} {ver} is not compatible with the running control plane ({cp})"); break
            addons[name] = ver
        elif act == "update-nodegroup":
            name, ver = s.get("nodegroup"), s.get("version")
            if name not in ngs:
                refuse(i, f"there is no node group '{name}'"); break
            if minor(ver) != minor(cp):
                refuse(i, f"a managed node group can only be updated to the control plane's version ({cp})"); break
            if minor(ver) <= minor(ngs[name]):
                refuse(i, f"{name} is already on {ngs[name]}"); break
            ngs[name] = ver
        elif act == "update-cluster":
            ver = s.get("version")
            if minor(ver) != minor(cp) + 1:
                refuse(i, f"the control plane moves one minor version at a time (it is on {cp})"); break
            blocking = [k for k, v in open_insights.items() if minor(v) <= minor(ver)]
            if blocking:
                refuse(i, f"an upgrade insight for {ver} or earlier is still open"); break
            bad = [n for n, v in addons.items() if ver not in compat.get((n, v), set())]
            if bad:
                refuse(i, f"installed add-on(s) not compatible with {ver}: {', '.join(sorted(bad))}"); break
            behind = [n for n, v in ngs.items() if minor(ver) - minor(v) > skew]
            if behind:
                refuse(i, f"node group(s) would be more than {skew} minors behind {ver}: {', '.join(sorted(behind))}"); break
            cp = ver
        else:
            refuse(i, f"unknown action '{act}'"); break
    except (ValueError, AttributeError, TypeError) as e:
        refuse(i, str(e)); break

if plan_ok:
    end = []
    if cp != target:
        end.append(f"the control plane ends on {cp}, not {target}")
    lag = [n for n, v in ngs.items() if v != target]
    if lag:
        end.append(f"node group(s) not on {target}: {', '.join(sorted(lag))}")
    inc = [n for n, v in addons.items() if target not in compat.get((n, v), set())]
    if inc:
        end.append(f"add-on(s) not compatible with {target}: {', '.join(sorted(inc))}")
    if end:
        print("  upgrade plan: every step is allowed, but " + "; ".join(end))
        plan_ok = False
    else:
        print(f"  upgrade plan: {len(steps)} steps, reaches {target} without breaking a rule")

for p in problems:
    print("  " + p)
ok = plan_ok and not problems and sum(wrong.values()) == 0
sys.exit(0 if ok else 1)
PY
rc=$?
[ $rc -eq 0 ] && pass "all scenarios right, and the upgrade plan reaches the target by the rules"
fail "not there yet. Re-work the areas with wrong answers from the fixtures, not by guessing."
