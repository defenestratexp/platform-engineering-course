#!/usr/bin/env bash
# Grades work/labeler.py black-box, with the challenge's .venv python.
#   Kubernetes: resets the fixture Deployments in m20-l04 and m20-l04-other on k3d-practice,
#     then runs a report, an apply, a second apply, another selector, and a 12-second watch
#     during which it creates and changes Deployments. It compares labels and
#     resourceVersions before and after each run.
#   Cloud Storage: resets the fake Cloud Storage API (setup.sh started it), runs a report, an
#     apply and a second apply with STORAGE_EMULATOR_HOST set, and reads the API's request log.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-m20/venv.sh"
m20_venv_require "$DRILL_DIR/requirements.txt"
require_kube

W="$DRILL_DIR/work"; RUN="$DRILL_DIR/.run"
[ -f "$W/labeler.py" ] || fail "work/labeler.py not found. Run ./setup.sh first."
kc get ns m20-l04 m20-l04-other >/dev/null 2>&1 || unrunnable "namespaces m20-l04 and m20-l04-other don't exist. Run ./setup.sh."
[ -s "$RUN/port" ] && check_port 127.0.0.1 "$(cat "$RUN/port")" \
    || unrunnable "the fake Cloud Storage API isn't running. Run ./setup.sh (it restarts it)."
PORT=$(cat "$RUN/port")

T=$(mktemp -d)
cleanup() { pkill -KILL -f "$T/labeler.py" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
cp "$W/labeler.py" "$T/labeler.py"

info "resetting the fixture Deployments"
for ns in m20-l04 m20-l04-other; do kc -n "$ns" delete deploy --all --wait=true >/dev/null 2>&1; done
kc apply -f "$DRILL_DIR/manifests/fixtures.yaml" >/dev/null || unrunnable "could not create the fixture Deployments."
# let the deployment controller finish writing status, so resourceVersions only change when
# the tool under test changes something
for ns in m20-l04 m20-l04-other; do
    kc -n "$ns" wait deploy --all --for=jsonpath='{.status.observedGeneration}'=1 --timeout=60s >/dev/null \
        || unrunnable "the fixture Deployments in $ns did not settle."
done
sleep 1

cat > "$T/check.py" <<'PY'
import json, os, subprocess, sys, time, urllib.request
from pathlib import Path

T, PY, PORT, CTX = Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
TOOL = str(T / "labeler.py")
GCS = f"http://127.0.0.1:{PORT}"
OWNERS = {"checkout": "payments", "search-api": "search", "web": "web-team", "metrics": "sre",
          "late-arrival": "payments", **{f"svc-{i:02d}": "platform" for i in range(1, 9)}}
owners = T / "owners.yaml"
owners.write_text("".join(f"{k}: {v}\n" for k, v in OWNERS.items()))
SHOP = "app.kubernetes.io/part-of=shop"
SVCS = [f"svc-{i:02d}" for i in range(1, 9)]

def die(msg):
    print(msg, file=sys.stderr); sys.exit(1)

def kc(*a, check=True):
    p = subprocess.run(["kubectl", "--context", CTX, *a], capture_output=True, text=True, timeout=60)
    if check and p.returncode != 0:
        print(f"kubectl {' '.join(a)} failed: {p.stderr}", file=sys.stderr); sys.exit(2)
    return p.stdout

def state(ns):
    items = json.loads(kc("-n", ns, "get", "deploy", "-o", "json"))["items"]
    return {d["metadata"]["name"]: (d["metadata"]["resourceVersion"], d["metadata"].get("labels", {})) for d in items}

def tool(*args, env=None, timeout=60):
    e = {"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", str(T)), "LANG": "C.UTF-8",
         "KUBECONFIG": os.environ.get("KUBECONFIG", str(Path.home() / ".kube" / "config"))}
    e.update(env or {})
    try:
        return subprocess.run([PY, TOOL, *args], capture_output=True, text=True, env=e, timeout=timeout)
    except subprocess.TimeoutExpired:
        die(f"labeler {' '.join(args)} did not finish within {timeout}s.")

def summary(desc, p, labelled, unknown, applied, code):
    if p.returncode != code:
        die(f"[{desc}] exit {p.returncode}, want {code}. stderr:\n{p.stderr[-1500:]}")
    try:
        got = json.loads(p.stdout)
    except ValueError:
        die(f"[{desc}] stdout must be one JSON object (logs go to stderr), got:\n{p.stdout[:800]}")
    want = {"labelled": sorted(labelled), "unknown": sorted(unknown), "applied": applied}
    if got != want:
        die(f"[{desc}] summary is\n  {json.dumps(got)}\nwant\n  {json.dumps(want)}")

K = ["k8s", "--context", CTX, "--namespace", "m20-l04", "--owners", str(owners)]

# ---- Kubernetes
before, other = state("m20-l04"), state("m20-l04-other")
p = tool(*K, "--selector", SHOP)
summary("k8s report", p, ["checkout", "search-api", *SVCS], ["legacy-cron"], False, 1)
if state("m20-l04") != before or state("m20-l04-other") != other:
    die("[k8s report] without --apply nothing may change, but Deployments were modified.")

p = tool(*K, "--selector", SHOP, "--apply")
summary("k8s --apply", p, ["checkout", "search-api", *SVCS], ["legacy-cron"], True, 1)
after = state("m20-l04")
for name, (rv, labels) in before.items():
    want = dict(labels)
    if name in ("checkout", "search-api", *SVCS):
        want["owner"] = OWNERS[name]
    if after[name][1] != want:
        die(f"[k8s --apply] deployment {name} has labels {after[name][1]}, want {want}. Add only the owner label; keep the rest.")
    if name in ("web", "legacy-cron", "metrics") and after[name][0] != rv:
        die(f"[k8s --apply] deployment {name} should not have been written to (its resourceVersion changed).")
if state("m20-l04-other") != other:
    die("[k8s --apply] a Deployment in namespace m20-l04-other changed. Only touch --namespace.")

p = tool(*K, "--selector", SHOP, "--apply")
summary("k8s --apply, second run", p, [], ["legacy-cron"], True, 1)
if state("m20-l04") != after:
    die("[k8s --apply, second run] nothing needed a label, but Deployments were written to. Make it idempotent.")

p = tool(*K, "--selector", "app.kubernetes.io/part-of=observability", "--apply")
summary("k8s --selector app.kubernetes.io/part-of=observability --apply", p, ["metrics"], [], True, 0)

# watch: create and change Deployments while the tool watches
base = state("m20-l04")
proc = subprocess.Popen([PY, TOOL, *K, "--selector", SHOP, "--apply", "--watch", "12"],
                        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                        env={"PATH": os.environ["PATH"], "HOME": os.environ.get("HOME", str(T)), "LANG": "C.UTF-8",
                             "KUBECONFIG": os.environ.get("KUBECONFIG", str(Path.home() / ".kube" / "config"))})
time.sleep(4)
def mk(name):
    manifest = {"apiVersion": "apps/v1", "kind": "Deployment",
                "metadata": {"name": name, "namespace": "m20-l04",
                             "labels": {"app.kubernetes.io/name": name, "app.kubernetes.io/part-of": "shop"}},
                "spec": {"replicas": 0, "selector": {"matchLabels": {"app.kubernetes.io/name": name}},
                         "template": {"metadata": {"labels": {"app.kubernetes.io/name": name}},
                                      "spec": {"containers": [{"name": "app", "image": "registry.k8s.io/pause:3.10"}]}}}}
    p = subprocess.run(["kubectl", "--context", CTX, "apply", "-f", "-"], input=json.dumps(manifest),
                       capture_output=True, text=True, timeout=60)
    if p.returncode != 0:
        print(f"kubectl apply failed: {p.stderr}", file=sys.stderr); sys.exit(2)
mk("late-arrival")
mk("late-unknown")
kc("-n", "m20-l04", "label", "deployment", "web", "owner-")
try:
    out, err = proc.communicate(timeout=30)
except subprocess.TimeoutExpired:
    proc.kill(); die("[k8s --watch 12] the tool was still running 30s later. Stop watching after --watch seconds.")
p = subprocess.CompletedProcess(proc.args, proc.returncode, out, err)
summary("k8s --watch 12 (late-arrival and late-unknown created, web's owner label removed)", p,
        ["late-arrival", "web"], ["late-unknown", "legacy-cron"], True, 1)
now = state("m20-l04")
if now["late-arrival"][1].get("owner") != "payments":
    die("[k8s --watch] late-arrival was created during the watch and should now have owner=payments.")
if now["web"][1].get("owner") != "web-team":
    die("[k8s --watch] web's owner label was removed during the watch and should have been put back (owner=web-team).")
if "owner" in now["late-unknown"][1]:
    die("[k8s --watch] late-unknown has no entry in the owners file and must not get an owner label.")

# ---- Cloud Storage
def admin(method, path):
    with urllib.request.urlopen(urllib.request.Request(GCS + path, method=method), timeout=5) as r:
        return json.load(r)

ENV = {"STORAGE_EMULATOR_HOST": GCS, "GOOGLE_CLOUD_PROJECT": "", "GOOGLE_APPLICATION_CREDENTIALS": ""}
G = ["gcs", "--project", "demo-project", "--owners", str(owners)]
LAB = ["platform-build-cache", "platform-logs-archive", "platform-tf-state", "shop-checkout-assets", "shop-search-index"]
UNK = ["shop-legacy-dumps", "shop-tmp"]
admin("POST", "/_admin/reset")
st0 = admin("GET", "/_admin/state")
p = tool(*G, env=ENV)
summary("gcs report", p, LAB, UNK, False, 1)
log = admin("GET", "/_admin/log")["requests"]
if any(r["method"] != "GET" for r in log):
    die("[gcs report] without --apply nothing may change, but the tool sent a PATCH.")
if admin("GET", "/_admin/state") != st0:
    die("[gcs report] bucket state changed without --apply.")

admin("POST", "/_admin/reset")
p = tool(*G, "--apply", env=ENV)
patches = [r for r in admin("GET", "/_admin/log")["requests"] if r["method"] == "PATCH"]
if patches and any("ifMetagenerationMatch" not in r["query"] for r in patches):
    die("[gcs --apply] every PATCH should carry an ifMetagenerationMatch precondition, so it can't overwrite a "
        "concurrent change and the client library will retry it on a transient error. stderr:\n" + p.stderr[-800:])
summary("gcs --apply", p, LAB, UNK, True, 1)
st = admin("GET", "/_admin/state")
want_owner = {"platform-build-cache": "platform", "platform-logs-archive": "platform", "platform-tf-state": "platform",
              "shop-checkout-assets": "payments", "shop-search-index": "search"}
for name, b in st0.items():
    want = dict(b["labels"])
    if name in want_owner:
        want["owner"] = want_owner[name]
    if st[name]["labels"] != want:
        die(f"[gcs --apply] bucket {name} has labels {st[name]['labels']}, want {want}.")
    if name not in want_owner and st[name]["metageneration"] != b["metageneration"]:
        die(f"[gcs --apply] bucket {name} should not have been written to.")
patches = [r for r in admin("GET", "/_admin/log")["requests"] if r["method"] == "PATCH"]
patched = {r["path"].rsplit("/", 1)[1] for r in patches}
if patched - set(want_owner):
    die(f"[gcs --apply] PATCHed buckets that needed no change: {sorted(patched - set(want_owner))}")

p = tool(*G, "--apply", env=ENV)
summary("gcs --apply, second run", p, [], UNK, True, 1)
log2 = admin("GET", "/_admin/log")["requests"]
if sum(r["method"] == "PATCH" for r in log2) != len(patches):
    die("[gcs --apply, second run] nothing needed a label, but the tool sent PATCH requests.")

# ---- a bad owners file: exit 3, no API calls
admin("POST", "/_admin/reset")
for desc, text in (("not a mapping", "- payments\n"), ("a team that isn't a string", "checkout: [payments]\n"),
                   ("not valid YAML", "checkout: [payments\n")):
    owners.write_text(text)
    for args in (G, K):
        p = tool(*args, "--apply", env=ENV)
        if p.returncode != 3:
            die(f"[owners file {desc}] labeler {args[0]}: exit {p.returncode}, want 3. stderr:\n{p.stderr[-600:]}")
if admin("GET", "/_admin/log")["requests"]:
    die("[bad owners file] the tool called the Cloud Storage API before validating the owners file.")
print("ok")
PY

info "running labeler.py against k3d-practice and the fake Cloud Storage API (about a minute)"
"$M20_PY" "$T/check.py" "$T" "$M20_PY" "$PORT" "$DRILL_KUBE_CONTEXT" 2>"$T/.err" >/dev/null; rc=$?
[ $rc = 2 ] && { sed 's/^/    /' "$T/.err" | head -n 20 >&2; unrunnable "kubectl failed while setting up the check."; }
if [ $rc -ne 0 ]; then
    sed 's/^/    /' "$T/.err" | head -n 30 >&2
    fail "labeler.py does not meet the contract."
fi
pass "labeler pages, selects, patches only what's missing, watches without missing events, and patches buckets with preconditions that make retries safe."
