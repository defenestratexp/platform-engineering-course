#!/usr/bin/env bash
# m06-l07 verify: grades the IP plan and the design review. Offline, no cloud.
#
#   1. plan.json must be a valid plan for requirements.json (rules in README.md).
#   2. If work/plan exists and is executable, it is run on requirements.json and on
#      every file in cases/, and each plan it prints must be valid too.
#   3. review.txt: every design-review answer must be right. Only salted digests of
#      the answers are stored here, and only the number of wrong answers is shown.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_cmd sha256sum

GRADER=$(mktemp)
trap 'rm -f "$GRADER" "${OUT:-}"' EXIT
cat > "$GRADER" <<'PY'
import ipaddress, json, math, sys

def problems(req, plan):
    errs = []
    sup = ipaddress.ip_network(req["supernet"])
    reserved = [(r["name"], ipaddress.ip_network(r["cidr"])) for r in req["reserved"]]
    regions = plan.get("regions") if isinstance(plan, dict) else None
    if not isinstance(regions, dict):
        return ['the plan has no "regions" object']
    used = []
    for name, r in req["regions"].items():
        p = regions.get(name)
        if not isinstance(p, dict):
            errs.append(f"{name}: missing from the plan")
            continue
        nets = {}
        for key in ("nodes", "pods", "services", "control_plane"):
            v = p.get(key)
            if not isinstance(v, str):
                errs.append(f"{name}.{key}: missing")
                continue
            try:
                nets[key] = ipaddress.IPv4Network(v, strict=True)
            except ValueError as e:
                errs.append(f"{name}.{key}: '{v}' is not a valid IPv4 network ({e})")
        if len(nets) < 4:
            continue
        n, pods, svc, cp = nets["nodes"], nets["pods"], nets["services"], nets["control_plane"]
        # node subnet primary range: 4 addresses reserved per subnet
        if not 9 <= n.prefixlen <= 29:
            errs.append(f"{name}.nodes: prefix /{n.prefixlen} is outside /9../29")
        elif n.num_addresses - 4 < r["max_nodes"]:
            errs.append(f"{name}.nodes: {n} holds {n.num_addresses - 4} nodes, needs {r['max_nodes']}")
        # pod secondary range: each node takes a block of the smallest power of two >= 2 x max pods
        per_node = 2 ** math.ceil(math.log2(2 * r["max_pods_per_node"]))
        need = r["max_nodes"] * per_node
        if pods.prefixlen > 24:
            errs.append(f"{name}.pods: /{pods.prefixlen} is smaller than the /24 minimum for a node pool")
        elif pods.num_addresses < need:
            errs.append(f"{name}.pods: {pods} has {pods.num_addresses} addresses, "
                        f"{r['max_nodes']} nodes x {per_node} per node needs {need}")
        if not 16 <= svc.prefixlen <= 28:
            errs.append(f"{name}.services: prefix /{svc.prefixlen} is outside /16../28")
        elif svc.num_addresses < r["services"]:
            errs.append(f"{name}.services: {svc} has {svc.num_addresses} addresses, needs {r['services']}")
        if cp.prefixlen != 28:
            errs.append(f"{name}.control_plane: must be exactly a /28, got /{cp.prefixlen}")
        for key, net in nets.items():
            label = f"{name}.{key} {net}"
            if not net.subnet_of(sup):
                errs.append(f"{label} is not inside the supernet {sup}")
            for rname, rnet in reserved:
                if net.overlaps(rnet):
                    errs.append(f"{label} overlaps reserved range {rnet} ({rname})")
            for olabel, onet in used:
                if net.overlaps(onet):
                    errs.append(f"{label} overlaps {olabel}")
            used.append((label, net))
    return errs

req = json.load(open(sys.argv[1]))
try:
    plan = json.load(open(sys.argv[2]))
except Exception as e:
    print(f"the plan is not valid JSON: {e}")
    sys.exit(1)
errs = problems(req, plan)
for e in errs[:12]:
    print(e)
if len(errs) > 12:
    print(f"... and {len(errs) - 12} more")
sys.exit(1 if errs else 0)
PY

# ---- 1. plan.json -----------------------------------------------------------------
REQ="$DRILL_DIR/requirements.json"
PLAN="$DRILL_DIR/plan.json"
[ -f "$PLAN" ] || fail "plan.json is missing. Write it (by hand or with work/plan) next to requirements.json."
info "plan.json against requirements.json"
if ! msg=$(python3 "$GRADER" "$REQ" "$PLAN"); then
    printf '%s\n' "$msg" | sed 's/^/  - /' >&2
    fail "plan.json is not a valid allocation."
fi
info "ok   plan.json"

# ---- 2. the optional tool ------------------------------------------------------------
TOOL="$DRILL_DIR/work/plan"
if [ -e "$TOOL" ]; then
    [ -x "$TOOL" ] || fail "work/plan exists but is not executable (chmod +x work/plan)."
    OUT=$(mktemp)
    for case in "$REQ" "$DRILL_DIR"/cases/*.json; do
        label=$(basename "$case")
        if ! (cd "$DRILL_DIR/work" && timeout 60 ./plan "$case") >"$OUT" 2>/dev/null; then
            fail "work/plan exited non-zero on $label."
        fi
        if ! msg=$(python3 "$GRADER" "$case" "$OUT"); then
            printf '%s\n' "$msg" | sed 's/^/  - /' >&2
            fail "work/plan printed an invalid plan for $label."
        fi
        info "ok   work/plan on $label"
    done
else
    info "no work/plan tool; grading plan.json only"
fi

# ---- 3. the design review -------------------------------------------------------------
ANSWERS="$DRILL_DIR/review.txt"
[ -f "$ANSWERS" ] || fail "review.txt is missing."
EXPECTED='
R01 a091662723dcb2b9f8a5ad13747df01c9ef4a668adaca5a858173ccaabcb785e
R02 0e14297c6c01adfb999b81b64586b4e46b4bc83de15afe944192e72f793469f6
R03 5da0375dc91a36d131442cd04d93b344faeac8944ab672287e1f1783dfd70faa
R04 1c60da5f8ea36b84d6ff1095a2a8b8e86c1cb3bd4a2f6fd6e38ff1a721c6d899
R05 f08d7490ec6635b2a8d73786772a2eafeaec9a0398bff92724a318ce6207dc2b
R06 0f8b59b99f270c35217d2d7e3682fe58154daeb204317edc8be9ce9e199e4113
R07 64ffaeeb9216b0acfaf5e8bd741bc51d4b9f07dec462cfbe9faaee88852f6277
R08 0da32819be99e8d486e18fd3b983ac8c8573a8d5acefdf0bdb987f01c80fe423
R09 a1ee30c078b3b126de6d6fdaaba790fd0bd5347da0a3436f9087806badfe725b
R10 943b1aeeb30bbed864ef17055090a1798a7ca6c36f80ef83b3b1677dd3373f02
R11 19d12efb063b8133a7bd09a758b19213bf9cc33bbd5c9e8da50fd223e92aefda
R12 7a428620ae035f2e8611e75d539a17606bcf3a63f2ca17257eaed7f398a5185d
'
declare -A given=()
while read -r id code extra; do
    case "$id" in ''|\#*) continue ;; esac
    [ -z "${extra:-}" ] || fail "review.txt: the line for $id has more than one answer."
    given[$id]=${code:-}
done < "$ANSWERS"
wrong=0; missing=()
while read -r id digest; do
    [ -n "$id" ] || continue
    code=${given[$id]:-}
    [ -n "$code" ] || { missing+=("$id"); continue; }
    got=$(printf 'm06-l07:%s:%s' "$id" "$(tr '[:lower:]' '[:upper:]' <<<"$code")" | sha256sum | cut -d' ' -f1)
    [ "$got" = "$digest" ] || wrong=$((wrong + 1))
done <<<"$EXPECTED"
[ ${#missing[@]} -eq 0 ] || fail "review.txt: no answer yet for ${missing[*]}"
[ $wrong -eq 0 ] || fail "review.txt: $wrong answer(s) are wrong. Work each one from the lesson, not by trial."
info "ok   review.txt"

pass "the IP plan is valid and the design review is correct"
