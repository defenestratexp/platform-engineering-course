#!/usr/bin/env bash
# Objective pass/fail for b13-k8s-write-deployment. No self-grading.
#
# Checks the LIVE objects in drill-b13 against the spec in README.md, however
# they got there:
#   - Deployment api: 3 replicas, all Ready; the rollout strategy, probes,
#     resources and security settings the spec asks for;
#   - Service api: three ready endpoints, and http://api/ answers 200 from
#     inside the namespace;
#   - PodDisruptionBudget: covers exactly the api pods and allows exactly one
#     voluntary disruption with all three healthy.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd python3
NS=drill-b13
kc get namespace $NS >/dev/null 2>&1 || unrunnable "namespace $NS is missing - run ./setup.sh first."

kc -n $NS get deploy api >/dev/null 2>&1 || fail "there is no Deployment named api in $NS."
assert_k8s_ready $NS api 3 "Check kubectl -n $NS get pods and describe the ones that aren't Ready."

kc -n $NS get deploy api -o json | python3 -c '
import json, sys
d = json.load(sys.stdin)

def bad(msg):
    print("FAIL: " + msg, file=sys.stderr); sys.exit(1)

spec = d["spec"]
if spec.get("replicas") != 3:
    bad("replicas is %s; the spec wants 3." % spec.get("replicas"))
labels = spec["template"]["metadata"].get("labels", {})
if labels.get("app.kubernetes.io/name") != "api":
    bad("the pod template is not labelled app.kubernetes.io/name: api.")
ru = (spec.get("strategy") or {}).get("rollingUpdate") or {}
if spec.get("strategy", {}).get("type", "RollingUpdate") != "RollingUpdate" or str(ru.get("maxUnavailable")) not in ("0", "0%") \
        or str(ru.get("maxSurge")) != "1":
    bad("the rollout strategy is %s; the spec wants RollingUpdate with maxUnavailable 0 and maxSurge 1."
        % json.dumps(spec.get("strategy")))
pod = spec["template"]["spec"]
cs = [c for c in pod["containers"] if c["name"] == "api"]
if len(pod["containers"]) != 1 or not cs:
    bad("the pod should have exactly one container, named api.")
c = cs[0]
if c.get("image") != "nginxinc/nginx-unprivileged:1.27-alpine":
    bad("the image is %s; the spec wants nginxinc/nginx-unprivileged:1.27-alpine." % c.get("image"))
ports = {p.get("name"): p.get("containerPort") for p in c.get("ports", [])}
if ports.get("http") != 8080:
    bad("the container must declare containerPort 8080 named http (it declares %s)." % ports)

def probe(kind, period, failures, timeout=None):
    p = c.get(kind)
    if not p:
        bad("the container has no %s." % kind)
    hg = p.get("httpGet")
    if not hg or hg.get("path") != "/" or hg.get("port") not in ("http", 8080):
        bad("%s must be an httpGet on path / against the http port (it is %s)." % (kind, json.dumps(p)))
    if p.get("periodSeconds", 10) != period:
        bad("%s periodSeconds is %s; the spec wants %d." % (kind, p.get("periodSeconds", 10), period))
    if p.get("failureThreshold", 3) != failures:
        bad("%s failureThreshold is %s; the spec wants %d." % (kind, p.get("failureThreshold", 3), failures))
    if timeout is not None and p.get("timeoutSeconds", 1) != timeout:
        bad("%s timeoutSeconds is %s; the spec wants %d." % (kind, p.get("timeoutSeconds", 1), timeout))

probe("startupProbe", 2, 30)
probe("readinessProbe", 5, 2)
probe("livenessProbe", 10, 3, timeout=2)

def qty(v):
    v = str(v)
    for suf, mul in (("Mi", 1), ("Gi", 1024), ("m", 0.001)):
        if v.endswith(suf):
            return float(v[:-len(suf)]) * mul
    return float(v)

r = c.get("resources") or {}
req, lim = r.get("requests") or {}, r.get("limits") or {}
if "cpu" not in req or abs(qty(req["cpu"]) - 0.05) > 1e-9:
    bad("requests.cpu is %s; the spec wants 50m." % req.get("cpu"))
if "memory" not in req or qty(req["memory"]) != 64:
    bad("requests.memory is %s; the spec wants 64Mi." % req.get("memory"))
if "memory" not in lim or qty(lim["memory"]) != 128:
    bad("limits.memory is %s; the spec wants 128Mi." % lim.get("memory"))
if "cpu" in lim:
    bad("there is a CPU limit (%s). The spec says none: CPU limits throttle a latency-sensitive API." % lim["cpu"])
sc, psc = c.get("securityContext") or {}, pod.get("securityContext") or {}
if not (sc.get("runAsNonRoot") or psc.get("runAsNonRoot")):
    bad("runAsNonRoot is not set (container or pod securityContext).")
if sc.get("allowPrivilegeEscalation") is not False:
    bad("the container securityContext must set allowPrivilegeEscalation: false.")
' || exit 1
info "Deployment api matches the spec, 3/3 Ready"

kc -n $NS get svc api >/dev/null 2>&1 || fail "there is no Service named api in $NS."
kc -n $NS get svc api -o json | python3 -c '
import json, sys
s = json.load(sys.stdin)["spec"]
def bad(msg):
    print("FAIL: " + msg, file=sys.stderr); sys.exit(1)
if s.get("type", "ClusterIP") != "ClusterIP":
    bad("Service api is type %s; the spec wants ClusterIP." % s.get("type"))
ports = s.get("ports", [])
if len(ports) != 1 or ports[0].get("port") != 80 or ports[0].get("targetPort") not in ("http", 8080):
    bad("Service api must expose port 80 to the pods'"'"' http port (it has %s)." % json.dumps(ports))
' || exit 1
ready_eps() {
    kc -n $NS get endpointslices -l kubernetes.io/service-name=api \
        -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' 2>/dev/null \
        | grep -c .
}
eps_ok() { [ "$(ready_eps)" -eq 3 ]; }
wait_for 30 eps_ok || fail "Service api has $(ready_eps) ready endpoint(s); it should have the 3 api pods."
kc -n $NS delete pod verify-curl --ignore-not-found --wait=true >/dev/null 2>&1
CODE=$(kc -n $NS run verify-curl --image=curlimages/curl:8.11.1 --restart=Never --rm -i --quiet \
        --command -- curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://api/ 2>/dev/null | tr -d '\r' | tail -c 3)
[ "$CODE" = "200" ] || fail "http://api/ from inside $NS answered '${CODE:-nothing}', not 200."
info "Service api: 3 ready endpoints, http://api/ answers 200"

PDB=$(kc -n $NS get pdb -o json | python3 -c '
import json, sys
items = json.load(sys.stdin)["items"]
print(" ".join(p["metadata"]["name"] for p in items))')
[ -n "$PDB" ] || fail "there is no PodDisruptionBudget in $NS."
[ "$(echo "$PDB" | wc -w)" -eq 1 ] || fail "there should be one PodDisruptionBudget for api; found: $PDB."
pdb_ok() {
    local s
    s=$(kc -n $NS get pdb "$PDB" -o jsonpath='{.status.expectedPods} {.status.currentHealthy} {.status.disruptionsAllowed}')
    PDB_STATUS=$s
    [ "$s" = "3 3 1" ]
}
PDB_STATUS=""
wait_for 30 pdb_ok || fail "PodDisruptionBudget $PDB reports expectedPods/currentHealthy/disruptionsAllowed = '$PDB_STATUS'; the spec wants it to cover the 3 api pods and allow exactly 1 disruption (want '3 3 1')."
info "PodDisruptionBudget $PDB covers 3 pods, allows 1 disruption"

pass "api is deployed to spec: probes, resources, rollout, Service and PDB all check out."
