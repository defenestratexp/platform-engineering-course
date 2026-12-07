#!/usr/bin/env bash
# Objective pass/fail for c9-terraform-write-module. No self-grading.
#
# Works on a copy of your *.tf and modules/ in .verify.work, so your own state and
# out/ are never touched. Asserts behaviour, not a particular way of writing it:
#   1. init, validate and plan succeed with the default apps;
#   2. the plan renders exactly one config per app, at out/<env>/<name>.json, with
#      the content the spec asks for, and app_urls is the spec's map;
#   3. it applies, the files on disk match, and a second plan is empty;
#   4. removing one app plans to delete that app's file and touch nothing else;
#   5. every out-of-spec input is rejected by validation at plan time, and the
#      edge values that ARE in spec still plan.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd python3

W="$DRILL_DIR/.verify.work"
LOG="$DRILL_DIR/.verify.log"
rm -rf "$W"
mkdir -p "$W" "$DRILL_DIR/.verify.plugins"
cp "$DRILL_DIR"/*.tf "$W"/
[ -d "$DRILL_DIR/modules" ] && cp -r "$DRILL_DIR/modules" "$W"/
export TF_PLUGIN_CACHE_DIR="$DRILL_DIR/.verify.plugins"
export TF_IN_AUTOMATION=1
tf() { terraform -chdir="$W" "$@"; }
show_log() { tail -n 25 "$LOG" | sed 's/^/    /' >&2; }

tf init -input=false -no-color >"$LOG" 2>&1 || { show_log; fail "terraform init failed (log above)."; }
tf validate -no-color >"$LOG" 2>&1 || { show_log; fail "terraform validate failed (log above)."; }
tf plan -input=false -no-color -out=p1.tfplan >"$LOG" 2>&1 || { show_log; fail "terraform plan failed with the default apps (log above)."; }
tf show -json p1.tfplan >"$W/p1.json" || fail "could not read the plan."

CHECK="$W/check.py"
cat >"$CHECK" <<'PY'
import json, os, sys

W = sys.argv[2]
APPS = {
    "checkout": {"environment": "prod", "replicas": 4, "port": 8443, "labels": {"team": "payments"}},
    "search": {"environment": "prod", "replicas": 2, "port": 8080, "labels": {"team": "discovery", "app": "spoofed"}},
    "ledger": {"environment": "staging", "replicas": 1, "port": 8080, "labels": {}},
}

def bad(msg):
    print("FAIL: " + msg, file=sys.stderr)
    sys.exit(1)

def expected(name, a):
    labels = dict(a["labels"])
    labels.update({"app": name, "env": a["environment"]})
    return {"name": name, "environment": a["environment"], "replicas": a["replicas"], "port": a["port"],
            "labels": labels}

def want_path(name, a):
    return os.path.join(W, "out", a["environment"], name + ".json")

def norm(fn):
    return os.path.normpath(fn if os.path.isabs(fn) else os.path.join(W, fn))

def walk(mod):
    for r in mod.get("resources", []):
        yield r
    for c in mod.get("child_modules", []):
        yield from walk(c)

def plan_check(path):
    plan = json.load(open(path))
    files = [r for r in walk(plan.get("planned_values", {}).get("root_module", {})) if r["type"] == "local_file"]
    if len(files) != len(APPS):
        bad("the plan renders %d config file(s); the spec wants exactly one per app (%d)." % (len(files), len(APPS)))
    by_path = {norm(r["values"]["filename"]): r for r in files}
    for name, a in APPS.items():
        p = want_path(name, a)
        r = by_path.get(p)
        if r is None:
            bad("no config planned at out/%s/%s.json (relative to the root module). Planned: %s"
                % (a["environment"], name, ", ".join(sorted(os.path.relpath(x, W) for x in by_path))))
        if '["%s"]' % name not in r["address"]:
            bad("%s is addressed %s; with for_each over the map it should be keyed by the app name." % (name, r["address"]))
        try:
            got = json.loads(r["values"]["content"])
        except (TypeError, ValueError):
            bad("the content planned for %s is not JSON." % name)
        if got != expected(name, a):
            bad("the content planned for %s is %s; the spec wants %s."
                % (name, json.dumps(got, sort_keys=True), json.dumps(expected(name, a), sort_keys=True)))
        if r["values"].get("file_permission") != "0644":
            bad("%s's file_permission is %r; the spec wants 0644." % (name, r["values"].get("file_permission")))
    urls = (plan.get("planned_values", {}).get("outputs", {}).get("app_urls") or {}).get("value")
    want = {n: "http://%s.%s.svc.cluster.local:%d" % (n, a["environment"], a["port"]) for n, a in APPS.items()}
    if urls != want:
        bad("output app_urls is %s; the spec wants %s." % (json.dumps(urls, sort_keys=True), json.dumps(want, sort_keys=True)))

def disk_check():
    for name, a in APPS.items():
        p = want_path(name, a)
        if not os.path.isfile(p):
            bad("after apply there is no file at out/%s/%s.json." % (a["environment"], name))
        if json.load(open(p)) != expected(name, a):
            bad("out/%s/%s.json on disk does not match the spec." % (a["environment"], name))

def removal_check(path):
    plan = json.load(open(path))
    for rc in plan.get("resource_changes", []):
        acts = rc["change"]["actions"]
        if acts in (["no-op"], ["read"]):
            continue
        before = (rc["change"].get("before") or {}).get("filename", "")
        if acts == ["delete"] and norm(before) == want_path("ledger", APPS["ledger"]):
            continue
        bad("removing only 'ledger' from apps also plans %s on %s. Each app must be independent of the others."
            % ("/".join(acts), rc["address"]))
    gone = [rc for rc in plan.get("resource_changes", []) if rc["change"]["actions"] == ["delete"]]
    if len(gone) != 1:
        bad("removing 'ledger' from apps should delete exactly its config file; the plan deletes %d resource(s)." % len(gone))

{"plan": lambda: plan_check(sys.argv[3]), "disk": disk_check, "removal": lambda: removal_check(sys.argv[3])}[sys.argv[1]]()
PY

python3 "$CHECK" plan "$W" "$W/p1.json" || exit 1
info "plan with the default apps matches the spec"

tf apply -input=false -no-color -auto-approve p1.tfplan >"$LOG" 2>&1 || { show_log; fail "terraform apply failed (log above)."; }
python3 "$CHECK" disk "$W" || exit 1
tf plan -input=false -no-color -detailed-exitcode >"$LOG" 2>&1
rc=$?
[ $rc -eq 0 ] || { show_log; fail "a second plan right after apply is not empty (exit $rc). The config does not converge."; }
info "applied; files on disk match; second plan is empty"

cat >"$W/minus-ledger.tfvars.json" <<'JSON'
{"apps": {"checkout": {"environment": "prod", "replicas": 4, "port": 8443, "labels": {"team": "payments"}},
          "search": {"environment": "prod", "labels": {"team": "discovery", "app": "spoofed"}}}}
JSON
tf plan -input=false -no-color -var-file=minus-ledger.tfvars.json -out=p2.tfplan >"$LOG" 2>&1 \
    || { show_log; fail "plan failed after removing one app (log above)."; }
tf show -json p2.tfplan >"$W/p2.json" || fail "could not read the plan."
python3 "$CHECK" removal "$W" "$W/p2.json" || exit 1
info "removing one app touches only that app"

# Each of these must be refused by a validation block, at plan time.
reject() {
    local why=$1 json=$2
    printf '%s\n' "$json" >"$W/bad.tfvars.json"
    if tf plan -input=false -no-color -var-file=bad.tfvars.json >"$LOG" 2>&1; then
        fail "the plan accepted $why. The spec says that must fail validation."
    fi
    grep -q "Invalid value for variable" "$LOG" \
        || { show_log; fail "$why failed, but not with a validation error (log above)."; }
}
reject "an app named 'Bad_Name'"      '{"apps": {"Bad_Name": {"environment": "dev"}}}'
reject "an app named '9lives'"        '{"apps": {"9lives": {"environment": "dev"}}}'
reject "a one-letter app name"        '{"apps": {"a": {"environment": "dev"}}}'
reject "a 32-character app name"      '{"apps": {"abcdefghijabcdefghijabcdefghijab": {"environment": "dev"}}}'
reject "environment 'qa'"             '{"apps": {"api": {"environment": "qa"}}}'
reject "environment 'Prod'"           '{"apps": {"api": {"environment": "Prod"}}}'
reject "replicas = 0"                 '{"apps": {"api": {"environment": "dev", "replicas": 0}}}'
reject "replicas = 11"                '{"apps": {"api": {"environment": "dev", "replicas": 11}}}'
reject "replicas = 2.5"               '{"apps": {"api": {"environment": "dev", "replicas": 2.5}}}'
reject "port = 80"                    '{"apps": {"api": {"environment": "dev", "port": 80}}}'
reject "port = 70000"                 '{"apps": {"api": {"environment": "dev", "port": 70000}}}'
info "out-of-spec inputs are all rejected by validation"

printf '%s\n' '{"apps": {"a1": {"environment": "dev", "replicas": 1, "port": 1024},
 "abcdefghijabcdefghijabcdefghija": {"environment": "staging", "replicas": 10, "port": 65535},
 "x-9": {"environment": "prod", "labels": {}}}}' >"$W/edge.tfvars.json"
tf plan -input=false -no-color -var-file=edge.tfvars.json >"$LOG" 2>&1 \
    || { show_log; fail "in-spec edge values (2- and 31-character names, replicas 1 and 10, ports 1024 and 65535) were rejected (log above)."; }
info "in-spec edge values still plan"

rm -rf "$W" "$LOG"
pass "the module renders each app's config to spec, keyed by app, and rejects bad input."
