#!/usr/bin/env bash
# l04 verify: plans work/ (terraform_data only, no providers, no credentials) and checks it
# against the project-factory contract in the README:
#   1. terraform fmt -check, init, validate;
#   2. a plan over the visible requests plus spec/heldout-requests/, with the alternative
#      stage outputs in spec/stage-outputs-alt/ (different billing account, folders and CI SA),
#      must model exactly the resources the contract requires, and nothing the stage doesn't own;
#   3. the root output `projects` must give each request's project ID and deployer email;
#   4. each request in spec/invalid-requests/ must make the plan fail on a deliberate check
#      (variable validation or precondition), not on a crash.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
. "$DRILL_DIR/tools.sh"
need_terraform
TF=$TERRAFORM
WORK="$DRILL_DIR/work"
[ -f "$WORK/main.tf" ] || fail "work/main.tf is missing. Run ./setup.sh first."

"$TF" fmt -check -recursive "$WORK" >/dev/null 2>&1 \
    || fail "terraform fmt -check fails on: $("$TF" fmt -check -recursive "$WORK" 2>&1 | tr '\n' ' '). Run terraform fmt -recursive work/."

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export TF_IN_AUTOMATION=1 TF_PLUGIN_CACHE_DIR="$tmp/plugin-cache"; mkdir -p "$TF_PLUGIN_CACHE_DIR"
copy() {
    mkdir -p "$1"
    (cd "$WORK" && tar cf - --exclude=.terraform --exclude='terraform.tfstate*' --exclude='*.tfplan' --exclude=.terraform.lock.hcl .) | (cd "$1" && tar xf -)
}
init() {
    if ! "$TF" -chdir="$1" init -input=false -backend=false -no-color >"$1.init.log" 2>&1; then
        grep -qiE 'registry|could not (retrieve|query)|failed to (install|query)|timeout' "$1.init.log" \
            && unrunnable "terraform init tried to download a provider and couldn't. This stage needs none: remove required_providers."
        fail "terraform init failed: $(grep -m1 -A4 Error "$1.init.log")"
    fi
}

# --- the main plan: visible + held-out requests, alternative stage outputs ---
d="$tmp/main"; copy "$d"
mkdir -p "$tmp/requests"
cp "$DRILL_DIR"/requests/*.yaml "$DRILL_DIR"/spec/heldout-requests/*.yaml "$tmp/requests/"
init "$d"
"$TF" -chdir="$d" validate -no-color >"$tmp/validate.log" 2>&1 \
    || { sed -n '1,25p' "$tmp/validate.log" >&2; fail "terraform validate failed (output above)."; }
if ! "$TF" -chdir="$d" plan -input=false -no-color -out="$tmp/p.tfplan" \
        -var "requests_dir=$tmp/requests" -var "stage_outputs_dir=$DRILL_DIR/spec/stage-outputs-alt" >"$tmp/plan.log" 2>&1; then
    sed -n '1,30p' "$tmp/plan.log" >&2
    fail "terraform plan failed for valid requests (output above). The root module must take -var requests_dir=... and -var stage_outputs_dir=... (absolute or relative paths)."
fi
"$TF" -chdir="$d" show -json "$tmp/p.tfplan" >"$tmp/plan.json"

python3 - "$tmp/plan.json" "$tmp/requests" "$DRILL_DIR/spec/stage-outputs-alt" <<'PY' || exit 1
import glob, json, os, sys
from collections import Counter
plan = json.load(open(sys.argv[1]))
org = json.load(open(os.path.join(sys.argv[3], "org.json")))
net = json.load(open(os.path.join(sys.argv[3], "network.json")))

def yaml_lite(path):
    """The request files use a tiny subset of YAML: scalars, one nested map, string lists."""
    out, stack = {}, []
    for raw in open(path):
        line = raw.split("#", 1)[0].rstrip()
        if not line.strip():
            continue
        ind = len(line) - len(line.lstrip())
        s = line.strip()
        if s.startswith("- "):
            if out[stack[-1]] is None:
                out[stack[-1]] = []
            out[stack[-1]].append(s[2:].strip()); continue
        k, _, v = s.partition(":")
        v = v.strip()
        if ind == 0:
            if v == "":
                out[k] = None; stack = [k]
            elif v == "[]":
                out[k] = []
            else:
                out[k] = int(v) if v.isdigit() else v
        else:
            parent = stack[-1]
            if not isinstance(out.get(parent), dict):
                out[parent] = {}
            out[parent][k] = v
    for k, v in out.items():
        if v is None:
            out[k] = []
    return out

SHORT = {"prod": "prd", "nonprod": "npd", "sandbox": "sbx"}
ROLES = {"prod": ["roles/container.viewer", "roles/logging.viewer", "roles/monitoring.viewer"],
         "nonprod": ["roles/container.developer", "roles/logging.viewer", "roles/monitoring.viewer"],
         "sandbox": ["roles/container.developer", "roles/logging.viewer", "roles/monitoring.viewer", "roles/storage.admin"]}
want, outputs = [], {}
for path in sorted(glob.glob(os.path.join(sys.argv[2], "*.yaml"))):
    key = os.path.basename(path)[:-5]
    r = yaml_lite(path)
    pid = f"{org['prefix']}-{r['team']}-{r['app']}-{SHORT[r['env']]}"
    dep = f"deployer@{pid}.iam.gserviceaccount.com"
    outputs[key] = {"project_id": pid, "deployer_email": dep}
    subnet = (r.get("network") or {}).get("subnet") if isinstance(r.get("network"), dict) else None
    want.append(("google_project", {"project_id": pid, "name": f"{r['team']}-{r['app']}-{r['env']}",
        "folder_id": org["folders"][r["env"]], "billing_account": org["billing_account"],
        "labels": {"team": r["team"], "app": r["app"], "env": r["env"], "cost-center": r["cost_center"], "managed-by": "project-factory"},
        "auto_create_network": False, "deletion_policy": "PREVENT" if r["env"] == "prod" else "DELETE"}))
    apis = {"iam.googleapis.com", "logging.googleapis.com", "monitoring.googleapis.com"} | set(r.get("apis") or [])
    if subnet:
        apis.add("compute.googleapis.com")
    for a in sorted(apis):
        want.append(("google_project_service", {"project": pid, "service": a, "disable_on_destroy": False}))
    want.append(("google_service_account", {"project": pid, "account_id": "deployer", "display_name": f"Deployer for {pid}"}))
    for role in ROLES[r["env"]]:
        want.append(("google_project_iam_member", {"project": pid, "role": role, "member": f"group:{r['owners_group']}"}))
    want.append(("google_project_iam_member", {"project": pid, "role": "roles/container.developer", "member": f"serviceAccount:{dep}"}))
    want.append(("google_service_account_iam_member", {"service_account_id": f"projects/{pid}/serviceAccounts/{dep}",
        "role": "roles/iam.serviceAccountTokenCreator", "member": f"serviceAccount:{org['ci_service_account']}"}))
    if subnet:
        want.append(("google_compute_shared_vpc_service_project", {"host_project": net["host_project"], "service_project": pid}))
        members = [f"serviceAccount:{dep}"] + ([] if r["env"] == "prod" else [f"group:{r['owners_group']}"])
        for m in members:
            want.append(("google_compute_subnetwork_iam_member", {"project": net["host_project"], "region": net["subnets"][subnet]["region"],
                "subnetwork": subnet, "role": "roles/compute.networkUser", "member": m}))
    want.append(("google_billing_budget", {"billing_account": org["billing_account"], "display_name": f"{pid}-budget",
        "project": f"projects/{pid}", "amount_usd": r["budget_usd"], "thresholds": [0.5, 0.9, 1.0]}))

def norm(v):
    if isinstance(v, float) and v.is_integer():
        return int(v)
    if isinstance(v, dict):
        return {k: norm(x) for k, x in v.items()}
    if isinstance(v, list):
        return [norm(x) for x in v]
    return v

def canon(t, a):
    return t + " " + json.dumps(norm(a), sort_keys=True, separators=(",", ":"))

problems = []
got = []
for rc in plan.get("resource_changes", []):
    if rc.get("mode") != "managed":
        continue
    if rc["type"] != "terraform_data":
        problems.append(f"{rc['address']} is a {rc['type']}; this stage models every GCP resource as terraform_data (see the contract)")
        continue
    inp = (rc.get("change", {}).get("after") or {}).get("input")
    if not isinstance(inp, dict) or "type" not in inp or "args" not in inp:
        problems.append(f"{rc['address']}: input must be an object with type and args")
        continue
    got.append((inp["type"], inp["args"], rc["address"]))

FORBIDDEN = {"google_folder": "folders belong to stage 1-org",
             "google_project_iam_policy": "authoritative for the whole project: it would remove service agents' grants",
             "google_project_iam_binding": "authoritative for a role: it fights every other stack that grants it",
             "google_organization_iam_member": "org IAM belongs to stage 1-org",
             "google_folder_iam_member": "folder IAM belongs to stage 1-org",
             "google_compute_network": "networks belong to stage 3-networks",
             "google_compute_subnetwork": "subnets belong to stage 3-networks"}
for t, a, addr in got:
    if t in FORBIDDEN:
        problems.append(f"{addr} models {t}: {FORBIDDEN[t]}")
    if t == "google_project_iam_member" and a.get("member") and str(a.get("role")) in ("roles/owner", "roles/editor", "roles/viewer"):
        problems.append(f"{addr} grants the basic role {a['role']} to {a['member']}")

w = Counter(canon(t, a) for t, a in want)
g = Counter(canon(t, a) for t, a, _ in got)
missing, extra = w - g, g - w
for c in sorted(missing.elements())[:15]:
    problems.append(f"missing: {c}")
if len(missing) > 15:
    problems.append(f"... and {sum(missing.values()) - 15} more missing")
for c in sorted(extra.elements())[:15]:
    if not any(c.startswith(t + " ") for t in FORBIDDEN):
        problems.append(f"not in the contract: {c}")

out = (plan.get("planned_values", {}).get("outputs", {}).get("projects") or {}).get("value")
if out != outputs:
    problems.append(f"output 'projects' is {json.dumps(out, sort_keys=True)}; expected a map of request name to {{project_id, deployer_email}} for every request")

if problems:
    print(f"{len(problems)} problem(s) in the plan over {len(outputs)} requests (3 visible, 2 held out; alternative stage outputs):", file=sys.stderr)
    for p in problems:
        print(f"    - {p}", file=sys.stderr)
    sys.exit(1)
print(f"  plan models exactly the {len(want)} resources the contract requires for {len(outputs)} requests")
PY

# --- requests that must be refused ---
for f in "$DRILL_DIR"/spec/invalid-requests/*.yaml; do
    n=$(basename "$f" .yaml)
    di="$tmp/bad-$n"; copy "$di"; mkdir -p "$tmp/req-$n"; cp "$f" "$tmp/req-$n/"
    init "$di"
    if "$TF" -chdir="$di" plan -input=false -no-color -var "requests_dir=$tmp/req-$n" \
            -var "stage_outputs_dir=$DRILL_DIR/stage-outputs" >"$di.log" 2>&1; then
        fail "spec/invalid-requests/$n.yaml planned successfully; the factory must refuse it ($(grep -m1 -E '^#' "$f" | sed 's/^# //'))."
    fi
    grep -qiE 'precondition failed|invalid value for (input )?variable' "$di.log" \
        || fail "spec/invalid-requests/$n.yaml fails, but not on a deliberate check: $(grep -m1 -A3 'Error:' "$di.log" | tr '\n' ' '). Add a validation or precondition with a clear message."
    info "refused $n.yaml ($(grep -m1 -oiE 'resource precondition failed|[a-z ]*precondition failed|invalid value for (input )?variable' "$di.log" | sed "s/^ *//"))"
done

pass "the project factory meets the contract, keeps to its stage, and refuses bad requests."
