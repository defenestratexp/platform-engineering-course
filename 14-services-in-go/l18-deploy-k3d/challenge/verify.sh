#!/usr/bin/env bash
# l18 verify: the notebin Deployment and Service in namespace m14-l18 on the k3d
# 'practice' cluster: replicas, secrets from Secrets, a hardened pod, resources, an
# image pinned to a tag, and an HTTPS answer from inside the cluster. Read-only, apart
# from one short-lived curl pod.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"

NS=m14-l18
require_kube
require_cmd python3
require_db
kc get ns "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh."
kc -n "$NS" get deploy notebin >/dev/null 2>&1 || fail "there is no Deployment $NS/notebin."
assert_k8s_ready "$NS" notebin 2 "Check 'kubectl -n $NS describe pod' and the events."

spec=$(kc -n "$NS" get deploy notebin -o json)
pw=$("$NB_DB" password web)
printf '%s' "$spec" | grep -qF -- "$pw" && fail "the database password appears in the Deployment spec."
printf '%s' "$spec" | python3 -I -c '
import json, re, sys
d = json.load(sys.stdin); pod = d["spec"]["template"]["spec"]
psc = pod.get("securityContext", {}); errs = []
if d["spec"].get("replicas", 1) < 2: errs.append("fewer than 2 replicas")
blob = json.dumps(pod)
if not re.search(r"\"secretKeyRef\"|\"secretRef\"", blob): errs.append("the database settings are not read from a Secret")
if not any("secret" in v for v in pod.get("volumes", [])): errs.append("no Secret is mounted as files (the TLS certificate and key)")
for c in pod["containers"]:
    n = c["name"]; sc = c.get("securityContext", {})
    img = c["image"]; last = img.split("/")[-1]
    if "@sha256:" not in img and (":" not in last or last.endswith(":latest")):
        errs.append(f"{n}: image {img} is not pinned to a tag or digest (and never :latest)")
    if not (sc.get("runAsNonRoot", psc.get("runAsNonRoot"))): errs.append(f"{n}: runAsNonRoot is not set")
    if not sc.get("runAsUser", psc.get("runAsUser")): errs.append(f"{n}: no numeric, non-zero runAsUser")
    if sc.get("allowPrivilegeEscalation", True): errs.append(f"{n}: allowPrivilegeEscalation is not false")
    if not sc.get("readOnlyRootFilesystem"): errs.append(f"{n}: the root filesystem is writable")
    if "ALL" not in [x.upper() for x in sc.get("capabilities", {}).get("drop", [])]: errs.append(f"{n}: capabilities are not all dropped")
    r = c.get("resources", {})
    if not r.get("requests", {}).get("cpu") or not r.get("requests", {}).get("memory"): errs.append(f"{n}: no cpu and memory requests")
    if not r.get("limits", {}).get("memory"): errs.append(f"{n}: no memory limit")
if errs: sys.exit("; ".join(errs))' 2>"$NB_TMP/err" || fail "$(cat "$NB_TMP/err")"

kc -n "$NS" get svc notebin -o jsonpath='{.spec.ports[*].port}' 2>/dev/null | grep -qw 443 \
    || fail "there is no Service $NS/notebin with port 443."
eps=$(kc -n "$NS" get endpointslices -l kubernetes.io/service-name=notebin -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}{" "}{end}' 2>/dev/null | wc -w)
[ "$eps" -ge 2 ] || fail "Service $NS/notebin has $eps endpoint(s); its selector should match both pods."

code=$(nb_curl_pod "$NS" "https://notebin.$NS.svc.cluster.local/")
[ -n "$code" ] || unrunnable "the curl pod did not run (can the cluster pull $NB_CURL_IMAGE?)."
[ "$code" = 200 ] || fail "https://notebin.$NS.svc/ returned $code from inside the cluster."
code=$(nb_curl_pod "$NS" "https://notebin.$NS.svc.cluster.local/note/view/1")
[ "$code" = 200 ] || fail "https://notebin.$NS.svc/note/view/1 returned $code: can the pods reach the database?"
pass "notebin runs on $DRILL_KUBE_CONTEXT: two hardened replicas, secrets from Secrets, answering over HTTPS."
