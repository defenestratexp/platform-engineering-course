#!/usr/bin/env bash
# Objective pass/fail for c10-terraform-count-to-foreach. No self-grading.
#
# Asserts the outcome, not a particular way of writing it:
#   - the state file is exactly what setup.sh left (the fix lives in code, so CI's
#     plan against the real state is clean; no apply, no state mv/rm);
#   - the plan destroys nothing, and creates only ledger-staging's namespace and
#     password;
#   - random_password.db and terraform_data.namespace each have one instance per
#     team environment, keyed "<team>-<env>";
#   - the five live namespaces keep their exact passwords;
#   - each namespace's input and the namespace_owners output match the spec.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd python3
[ -f "$DRILL_DIR/.drill-baseline.json" ] || unrunnable "no baseline - run ./setup.sh first."
[ -f "$DRILL_DIR/terraform.tfstate" ] || fail "terraform.tfstate is gone. Re-run ./setup.sh; the fix belongs in the code."
tf() { terraform -chdir="$DRILL_DIR" "$@"; }
trap 'rm -f "$DRILL_DIR"/.verify.*' EXIT

python3 - "$DRILL_DIR" <<'PY' || exit 1
import hashlib, json, sys, os
d = sys.argv[1]
b = json.load(open(os.path.join(d, ".drill-baseline.json")))
if hashlib.sha256(open(os.path.join(d, "terraform.tfstate"), "rb").read()).hexdigest() != b["state_sha256"]:
    print("FAIL: terraform.tfstate has changed since setup (apply, state mv/rm or import). CI plans against "
          "the untouched production state, so the refactor has to be expressed in code. Re-run ./setup.sh.",
          file=sys.stderr)
    sys.exit(1)
PY

tf plan -input=false -lock=false -no-color -out=.verify.tfplan >"$DRILL_DIR/.verify.log" 2>&1 \
    || { tail -n 25 "$DRILL_DIR/.verify.log" | sed 's/^/    /' >&2; fail "terraform plan errors (log above)."; }
tf show -json .verify.tfplan >"$DRILL_DIR/.verify.json" || fail "could not read the plan."

python3 - "$DRILL_DIR/.drill-baseline.json" "$DRILL_DIR/.verify.json" <<'PY' || exit 1
import hashlib, json, sys

base = json.load(open(sys.argv[1]))["passwords"]
plan = json.load(open(sys.argv[2]))
TEAMS = {
    "payments": ("pay-oncall", {"dev": "2", "prod": "8"}),
    "search": ("search-sre", {"dev": "2", "prod": "16"}),
    "ledger": ("ledger-team", {"prod": "4", "staging": "2"}),
}
WANT = {"%s-%s" % (t, e): {"name": "%s-%s" % (t, e), "team": t, "env": e, "owner": o, "cpu": c}
        for t, (o, envs) in TEAMS.items() for e, c in envs.items()}
NEW = {"ledger-staging"}

def bad(msg):
    print("FAIL: " + msg, file=sys.stderr)
    sys.exit(1)

def key_of(addr):
    if '["' in addr:
        return addr.split('["', 1)[1].rsplit('"]', 1)[0]
    return None

for rc in plan.get("resource_changes", []):
    acts = rc["change"]["actions"]
    if "delete" in acts:
        bad("the plan would %s %s. Nothing live may be destroyed or replaced." % (" then ".join(acts), rc["address"]))
    if "create" in acts and key_of(rc["address"]) not in NEW:
        bad("the plan would create %s. Only ledger-staging is new; everything else already exists in state."
            % rc["address"])

planned = [r for r in plan.get("planned_values", {}).get("root_module", {}).get("resources", [])
           if r["mode"] == "managed"]
for rtype, rname in (("random_password", "db"), ("terraform_data", "namespace")):
    got = {r["index"]: r for r in planned if r["type"] == rtype and r["name"] == rname}
    if not got:
        bad("there is no %s.%s in the plan. Keep the resource names; change how they are keyed." % (rtype, rname))
    if set(got) != set(WANT):
        bad("%s.%s is keyed %s; the spec wants one instance per team environment, keyed %s."
            % (rtype, rname, sorted(map(str, got)), sorted(WANT)))
    for k, r in got.items():
        if rtype == "random_password" and k in base:
            res = r["values"].get("result")
            if res is None or hashlib.sha256(res.encode()).hexdigest() != base[k]:
                bad("%s's database password would change. Every app in that namespace loses its database." % k)
        if rtype == "terraform_data":
            inp = r["values"].get("input")
            if inp != WANT[k]:
                bad("terraform_data.namespace[\"%s\"] input is %s; the spec wants %s."
                    % (k, json.dumps(inp, sort_keys=True), json.dumps(WANT[k], sort_keys=True)))

out = (plan.get("planned_values", {}).get("outputs", {}).get("namespace_owners") or {}).get("value")
want_out = {k: v["owner"] for k, v in WANT.items()}
if out != want_out:
    bad("output namespace_owners is %s; the spec wants %s." % (json.dumps(out, sort_keys=True),
                                                             json.dumps(want_out, sort_keys=True)))
PY

pass "count is gone, every namespace is keyed by name, the five live passwords survive, and only ledger-staging is new."
