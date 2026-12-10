#!/usr/bin/env bash
# l03 verify: the shop's cluster cost can be allocated.
#   1. the five Deployments exist with their original replica counts and are rolled out
#   2. every running pod carries team and cost-center labels that match data/cmdb.csv
#   3. every container and init container requests cpu and memory, sized from
#      data/usage.csv: at least the p95, at most 1.5 x the p95
#   4. work/allocation.json matches the allocation computed here from the pods' live
#      requests and data/pricing.json, with the rules in README.md
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd python3
NSS="m21-l03-shop m21-l03-search m21-l03-shared"
for ns in $NSS; do
    kc get namespace "$ns" >/dev/null 2>&1 || fail "namespace $ns does not exist. Run ./setup.sh first."
done
[ -f "$DRILL_DIR/work/allocation.json" ] || fail "work/allocation.json is missing. Run ./setup.sh first."
for d in m21-l03-shop/checkout-api m21-l03-shop/catalog-api m21-l03-shop/catalog-indexer \
         m21-l03-search/search-api m21-l03-shared/edge-proxy; do
    kc -n "${d%/*}" get deploy "${d#*/}" >/dev/null 2>&1 \
        || fail "deployment $d is gone. Fix the workloads; don't delete them."
    kc -n "${d%/*}" rollout status "deploy/${d#*/}" --timeout=90s >/dev/null 2>&1 \
        || fail "deployment $d is not fully rolled out (kubectl -n ${d%/*} get pods)."
done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for ns in $NSS; do
    kc -n "$ns" get deploy -o json > "$T/$ns.deploy.json" || fail "cannot list deployments in $ns"
    kc -n "$ns" get pods -o json > "$T/$ns.pods.json" || fail "cannot list pods in $ns"
done

python3 - "$DRILL_DIR" "$T" $NSS <<'PY'
import csv, json, re, sys
DIR, T, nss = sys.argv[1], sys.argv[2], sys.argv[3:]
problems = []
REPLICAS = {"checkout-api": 2, "catalog-api": 2, "catalog-indexer": 1, "search-api": 3, "edge-proxy": 2}

def cpu(q):
    q = str(q)
    return float(q[:-1]) / 1000 if q.endswith("m") else float(q)
UNITS = {"Ki": 2**10, "Mi": 2**20, "Gi": 2**30, "Ti": 2**40, "k": 1e3, "M": 1e6, "G": 1e9, "T": 1e12, "": 1}
def mem(q):
    m = re.fullmatch(r"([0-9.]+(?:e[0-9]+)?)(Ki|Mi|Gi|Ti|k|M|G|T|)", str(q))
    if not m:
        raise ValueError(q)
    return float(m.group(1)) * UNITS[m.group(2)]

cmdb = {r["app"]: r for r in csv.DictReader(open(f"{DIR}/data/cmdb.csv"))}
usage = {}
for r in csv.DictReader(open(f"{DIR}/data/usage.csv")):
    usage.setdefault(r["app"], {})[r["container"]] = r
price = json.load(open(f"{DIR}/data/pricing.json"))

pods = []
for ns in nss:
    for d in json.load(open(f"{T}/{ns}.deploy.json"))["items"]:
        name = d["metadata"]["name"]
        if name in REPLICAS and d["spec"].get("replicas") != REPLICAS[name]:
            problems.append(f"deployment {ns}/{name} has {d['spec'].get('replicas')} replicas; leave it at {REPLICAS[name]}")
    for p in json.load(open(f"{T}/{ns}.pods.json"))["items"]:
        if p["metadata"].get("deletionTimestamp") or p["status"].get("phase") in ("Succeeded", "Failed"):
            continue
        pods.append(p)

direct = {}
bad_labels, bad_req = {}, {}
for p in pods:
    ns, pn = p["metadata"]["namespace"], p["metadata"]["name"]
    labels = p["metadata"].get("labels", {})
    app = labels.get("app.kubernetes.io/name")
    if app not in cmdb:
        problems.append(f"pod {ns}/{pn} is not one of the shop's workloads (no known app.kubernetes.io/name)")
        continue
    want = cmdb[app]
    if labels.get("team") != want["team"] or labels.get("cost-center") != want["cost_center"]:
        bad_labels[app] = (labels.get("team"), labels.get("cost-center"))
    req = {"init": [0.0, 0.0], "main": [0.0, 0.0]}
    init_max = [0.0, 0.0]
    seen = set()
    for kind, key in (("init", "initContainers"), ("container", "containers")):
        for c in p["spec"].get(key, []):
            seen.add(c["name"])
            u = usage.get(app, {}).get(c["name"])
            r = (c.get("resources") or {}).get("requests") or {}
            if u is None:
                problems.append(f"{ns}/{app}: container {c['name']} is not in data/usage.csv; keep the original containers")
                continue
            try:
                cc, mm = cpu(r["cpu"]), mem(r["memory"])
            except KeyError as e:
                bad_req.setdefault(app, []).append(f"{c['name']} has no {e.args[0]} request")
                continue
            except ValueError as e:
                bad_req.setdefault(app, []).append(f"{c['name']} has a request I can't parse: {e}")
                continue
            lo_c, lo_m = int(u["cpu_p95_m"]) / 1000, int(u["mem_p95_mi"]) * 2**20
            if not (lo_c - 1e-9 <= cc <= 1.5 * lo_c + 1e-9):
                bad_req.setdefault(app, []).append(f"{c['name']} cpu request {r['cpu']} is outside [{u['cpu_p95_m']}m, {1.5*int(u['cpu_p95_m']):g}m]")
            if not (lo_m - 1 <= mm <= 1.5 * lo_m + 1):
                bad_req.setdefault(app, []).append(f"{c['name']} memory request {r['memory']} is outside [{u['mem_p95_mi']}Mi, {1.5*int(u['mem_p95_mi']):g}Mi]")
            if kind == "init":
                init_max = [max(init_max[0], cc), max(init_max[1], mm)]
            else:
                req["main"][0] += cc; req["main"][1] += mm
    missing = set(usage.get(app, {})) - seen
    if missing:
        problems.append(f"{ns}/{app}: container(s) {', '.join(sorted(missing))} are missing; keep the original containers")
    eff_cpu = max(init_max[0], req["main"][0])
    eff_mem = max(init_max[1], req["main"][1]) / 2**30
    cost = (eff_cpu * price["vcpu_hour_usd"] + eff_mem * price["gib_hour_usd"]) * price["hours_per_month"]
    direct[want["team"]] = direct.get(want["team"], 0.0) + cost

for app, (t, cc) in sorted(bad_labels.items()):
    problems.append(f"{app}: pods are labelled team={t!r} cost-center={cc!r}; the CMDB disagrees")
for app, msgs in sorted(bad_req.items()):
    for m in sorted(set(msgs)):
        problems.append(f"{app}: {m}")

if not problems:
    product = [a["team"] for a in cmdb.values() if a["product_team"] == "yes"]
    product = sorted(set(product))
    shared = sum(v for t, v in direct.items() if t not in product)
    ptot = sum(direct.get(t, 0.0) for t in product)
    pool = (price["node_pool"]["vcpu"] * price["vcpu_hour_usd"] +
            price["node_pool"]["memory_gib"] * price["gib_hour_usd"]) * price["hours_per_month"]
    idle = pool - sum(direct.values())
    want = {t: direct.get(t, 0.0) + shared * direct.get(t, 0.0) / ptot for t in product}
    want["platform"] = idle
    try:
        got = json.load(open(f"{DIR}/work/allocation.json"))
        assert isinstance(got, dict)
    except Exception as e:
        print(f"work/allocation.json is not a JSON object: {e}", file=sys.stderr); sys.exit(1)
    num = lambda x: isinstance(x, (int, float)) and not isinstance(x, bool)
    gt = got.get("teams") if isinstance(got.get("teams"), dict) else {}
    if sorted(gt) != sorted(want):
        problems.append(f"allocation.teams has {sorted(gt)}; it needs exactly {sorted(want)}")
    for t, w in want.items():
        if t in gt and not (num(gt[t]) and abs(gt[t] - w) <= 0.02):
            problems.append(f"allocation.teams.{t} = {gt[t]} does not match the live requests")
    for k, w in (("idle_usd", idle), ("total_usd", pool)):
        if not (num(got.get(k)) and abs(got[k] - w) <= 0.02):
            problems.append(f"allocation.{k} = {got.get(k)} is wrong")
    if not problems and num(got.get("total_usd")) and abs(sum(gt.values()) - got["total_usd"]) > 0.05:
        problems.append("allocation.teams does not add up to total_usd: every dollar of the pool lands on a team")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems[:40]:
        print(f"    - {p}", file=sys.stderr)
    sys.exit(1)
PY
[ $? = 0 ] || fail "the shop's cluster cost can't be allocated yet (list above)."
pass "every pod is labelled and sized from usage, and the allocation accounts for every dollar of the pool."
