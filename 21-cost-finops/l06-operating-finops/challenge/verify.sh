#!/usr/bin/env bash
# l06 verify: two parts.
#   1. the guardrail: a ValidatingAdmissionPolicy + binding labelled
#      course-lesson=m21-l06 is in the cluster in Deny mode, and it admits or rejects a
#      battery of Pods and Deployments (server-side dry run) exactly as README.md says, in
#      three throwaway namespaces that are deleted again on exit
#   2. work/alerts.json: the budget alerts and anomalies for December, checked against
#      the answer key
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd python3
[ -f "$DRILL_DIR/work/alerts.json" ] || fail "work/alerts.json is missing. Run ./setup.sh first."

# 1. the guardrail ---------------------------------------------------------------------
sel=course=platform-engineering,course-lesson=m21-l06
pols=$(kc get validatingadmissionpolicy -l "$sel" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null)
binds=$(kc get validatingadmissionpolicybinding -l "$sel" -o jsonpath='{range .items[*]}{.metadata.name}={.spec.validationActions}{"\n"}{end}' 2>/dev/null)
[ -n "$pols" ] || fail "no ValidatingAdmissionPolicy labelled course=platform-engineering,course-lesson=m21-l06. Apply work/guardrail.yaml."
[ -n "$binds" ] || fail "no ValidatingAdmissionPolicyBinding labelled course=platform-engineering,course-lesson=m21-l06."
echo "$binds" | grep -q Deny || fail "no binding uses validationActions Deny: a guardrail that only warns or audits stops nothing."

NSS="m21-l06-enforced m21-l06-approved m21-l06-open"
cleanup() { kc delete namespace $NSS --ignore-not-found --wait=false >/dev/null 2>&1; }
trap cleanup EXIT
cleanup
for ns in $NSS; do
    deadline=$(( SECONDS + 60 ))
    while kc get namespace "$ns" >/dev/null 2>&1 && [ $SECONDS -lt $deadline ]; do sleep 1; done
    kc create namespace "$ns" >/dev/null || unrunnable "could not create test namespace $ns"
done
kc label namespace m21-l06-enforced m21-l06-approved m21-l06-open course=platform-engineering >/dev/null
kc label namespace m21-l06-enforced finops.example.com/enforce=true >/dev/null
kc label namespace m21-l06-approved finops.example.com/enforce=true finops.example.com/large-machines=approved >/dev/null
sleep 3   # let the API server's namespace cache catch up with the new labels

python3 - <<'PY'
import copy, json, os, subprocess, sys, time
CTX = os.environ.get("DRILL_KUBE_CONTEXT", "k3d-practice")
OK = {"team": "checkout", "cost-center": "cc-1200"}
REQ = {"requests": {"cpu": "50m", "memory": "64Mi"}}

def pod(ns, labels=OK, containers=None, init=None, node_selector=None):
    spec = {"containers": containers or [{"name": "app", "image": "busybox:1.37", "resources": REQ}]}
    if init is not None:
        spec["initContainers"] = init
    if node_selector:
        spec["nodeSelector"] = node_selector
    return {"apiVersion": "v1", "kind": "Pod",
            "metadata": {"name": "probe", "namespace": ns, "labels": dict(labels)}, "spec": spec}

def deploy(ns, labels=OK, containers=None):
    p = pod(ns, labels, containers)
    sel = {"app": "probe"}
    return {"apiVersion": "apps/v1", "kind": "Deployment",
            "metadata": {"name": "probe", "namespace": ns},
            "spec": {"replicas": 1, "selector": {"matchLabels": sel},
                     "template": {"metadata": {"labels": {**p["metadata"]["labels"], **sel}}, "spec": p["spec"]}}}

E, A, O = "m21-l06-enforced", "m21-l06-approved", "m21-l06-open"
nolim = [{"name": "app", "image": "busybox:1.37"}]
cases = [
    ("a labelled, sized pod", pod(E), True),
    ("a pod without a team label", pod(E, {"cost-center": "cc-1200"}), False),
    ("a pod labelled team=Checkout", pod(E, {"team": "Checkout", "cost-center": "cc-1200"}), False),
    ("a pod labelled cost-center=CC-1200", pod(E, {"team": "checkout", "cost-center": "CC-1200"}), False),
    ("a pod labelled cost-center=1200", pod(E, {"team": "checkout", "cost-center": "1200"}), False),
    ("a pod whose container requests cpu but not memory",
     pod(E, containers=[{"name": "app", "image": "busybox:1.37", "resources": {"requests": {"cpu": "50m"}}}]), False),
    ("a pod whose second container has no requests",
     pod(E, containers=[{"name": "app", "image": "busybox:1.37", "resources": REQ}, {"name": "sidecar", "image": "busybox:1.37"}]), False),
    ("a pod whose init container has no requests", pod(E, init=[{"name": "init", "image": "busybox:1.37"}]), False),
    ("a pod whose init container is sized", pod(E, init=[{"name": "init", "image": "busybox:1.37", "resources": REQ}]), True),
    ("a pod selecting machine family m3", pod(E, node_selector={"cloud.google.com/machine-family": "m3"}), False),
    ("a pod selecting instance type a3-highgpu-8g", pod(E, node_selector={"node.kubernetes.io/instance-type": "a3-highgpu-8g"}), False),
    ("a pod selecting machine family n2", pod(E, node_selector={"cloud.google.com/machine-family": "n2"}), True),
    ("a pod selecting instance type e2-standard-4", pod(E, node_selector={"node.kubernetes.io/instance-type": "e2-standard-4"}), True),
    ("a labelled, sized deployment", deploy(E), True),
    ("a deployment whose pods have no cost-center label", deploy(E, {"team": "checkout"}), False),
    ("a deployment whose container has no requests", deploy(E, containers=nolim), False),
    ("in an approved namespace, a labelled, sized pod on m3", pod(A, node_selector={"cloud.google.com/machine-family": "m3"}), True),
    ("in an approved namespace, an unlabelled pod on m3", pod(A, {}, node_selector={"cloud.google.com/machine-family": "m3"}), False),
    ("in a namespace without the enforce label, a bare pod", pod(O, {}, containers=nolim), True),
    ("in a namespace without the enforce label, a bare deployment", deploy(O, {}, containers=nolim), True),
]

def admitted(obj):
    p = subprocess.run(["kubectl", "--context", CTX, "create", "--dry-run=server", "-f", "-"],
                       input=json.dumps(obj), capture_output=True, text=True)
    return p.returncode == 0, (p.stderr or p.stdout).strip().splitlines()[-1:] or [""]

wrong = []
for desc, obj, want in cases:
    got, msg = admitted(obj)
    if got != want:   # the namespace cache can lag a fresh label by a moment; ask again once
        time.sleep(3)
        got, msg = admitted(obj)
    if got != want:
        wrong.append(f"{desc}: {'admitted' if got else 'rejected'}, should be {'admitted' if want else 'rejected'}"
                     + ("" if got else f" ({msg[0][:160]})"))
if wrong:
    print(f"{len(wrong)} of {len(cases)} admission checks are wrong:", file=sys.stderr)
    for w in wrong:
        print(f"    - {w}", file=sys.stderr)
    sys.exit(1)
print(f"  all {len(cases)} admission checks behave as specified")
PY
[ $? = 0 ] || fail "the guardrail does not behave as specified (list above)."

# 2. budget alerts and anomalies -------------------------------------------------------
python3 - "$DRILL_DIR" <<'PY'
import base64, json, sys, zlib
DIR = sys.argv[1]
want = json.loads(zlib.decompress(base64.b64decode(open(f"{DIR}/answers.dat").read())))
try:
    got = json.load(open(f"{DIR}/work/alerts.json"))
    assert isinstance(got, dict)
except Exception as e:
    print(f"work/alerts.json is not a JSON object: {e}", file=sys.stderr); sys.exit(1)
problems = []
gb = got.get("budget_alerts") if isinstance(got.get("budget_alerts"), dict) else {}
total = wrong = 0
for p, ths in want["budget_alerts"].items():
    g = gb.get(p) if isinstance(gb.get(p), dict) else {}
    for k, w in ths.items():
        total += 1
        if k not in g:
            problems.append(f"budget_alerts.{p}.{k} is missing (use null if it never fires)")
        elif g[k] is not None and not (isinstance(g[k], str) and len(g[k]) == 10 and g[k][4] == "-"):
            problems.append(f"budget_alerts.{p}.{k} = {g[k]!r} is not a YYYY-MM-DD date or null")
        elif g[k] != w:
            wrong += 1
if wrong:
    problems.append(f"budget_alerts: {wrong} of the {total} first-firing dates are wrong")
ga = got.get("anomalies")
norm = lambda xs: sorted((a.get("project"), a.get("date")) for a in xs if isinstance(a, dict))
if not isinstance(ga, list):
    problems.append("anomalies must be a list")
else:
    g, w = set(norm(ga)), set(norm(want["anomalies"]))
    if g != w:
        problems.append(f"anomalies: {len(g & w)} of yours are right, {len(g - w)} shouldn't be there, {len(w - g)} are missing")
if problems:
    print(f"{len(problems)} problem(s) in work/alerts.json:", file=sys.stderr)
    for x in problems:
        print(f"    - {x}", file=sys.stderr)
    sys.exit(1)
PY
[ $? = 0 ] || fail "the budget alerts and anomalies don't match (list above)."
pass "the guardrail rejects what it should and nothing else, and December's alerts are right."
