#!/usr/bin/env bash
# l02 verify: grades the WebService platform API (work/crd.yaml) and the renderer
# (work/render, or a Go module in work/) from the outside.
#   1. installs work/crd.yaml; checks scope, names and the developer-facing field budget.
#   2. sends good and bad WebServices as server-side dry runs: bad ones must be refused,
#      and omitted fields must come back with the platform defaults.
#   3. creates the samples/ WebServices, feeds each (as the API server returns it, with its
#      Namespace) to your renderer, checks every generated object against the platform
#      policy, and applies them for real.
#   4. checks the renderer is deterministic, refuses a namespace with no team, and that
#      deleting a WebService garbage-collects what was generated from it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
require_kube

W="$DRILL_DIR/work"
[ -f "$W/crd.yaml" ] || fail "work/crd.yaml does not exist. Run ./setup.sh first."
for ns in m15-l02-payments m15-l02-search m15-l02-gateway m15-l02-orphan; do
    kc get namespace "$ns" >/dev/null 2>&1 || fail "namespace $ns is missing. Run ./setup.sh first."
done
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# ------------------------------------------------------------- the renderer ----
if [ -f "$W/go.mod" ]; then
    require_cmd go
    info "building work/ with go build"
    cp -R "$W" "$T/src"
    ( cd "$T/src" && go build -o "$T/render" . ) >"$T/build.out" 2>&1 \
        || { sed 's/^/    /' "$T/build.out" | head -15 >&2; fail "work/ does not build with go build."; }
    RENDER="$T/render"
elif [ -x "$W/render" ]; then
    RENDER="$W/render"
else
    fail "no renderer: make work/render executable, or put a Go main package (go.mod) in work/."
fi

# ---------------------------------------------------------------- the CRD ----
CRD=webservices.l02.course.example.dev
info "installing work/crd.yaml"
kc apply --server-side --force-conflicts -f "$W/crd.yaml" >"$T/apply.out" 2>&1 \
    || { sed 's/^/    /' "$T/apply.out" | head -8 >&2; fail "the API server refused work/crd.yaml."; }
kc wait --for=condition=Established "crd/$CRD" --timeout=30s >/dev/null 2>&1 \
    || fail "CRD $CRD did not become Established."
wait_for 20 kc get webservices -A || fail "kubectl get webservices does not work 20s after the CRD was installed."

info "clearing WebServices left by earlier runs"
for ns in m15-l02-payments m15-l02-search m15-l02-orphan; do
    kc -n "$ns" delete webservices --all --wait=true >/dev/null 2>&1
    kc -n "$ns" delete deploy,svc,hpa,pdb,networkpolicy -l app.kubernetes.io/managed-by=webservice-renderer --wait=true >/dev/null 2>&1
done

info "checking the API, then rendering the samples (about 30 seconds)"
DRILL_KUBE_CONTEXT="$DRILL_KUBE_CONTEXT" python3 - "$DRILL_DIR" "$RENDER" "$T" <<'PY'
import json, os, re, subprocess, sys, time
from decimal import Decimal

DIR, RENDER, TMP = sys.argv[1], sys.argv[2], sys.argv[3]
CTX = os.environ["DRILL_KUBE_CONTEXT"]
CRD = "webservices.l02.course.example.dev"
GV = "l02.course.example.dev/v1alpha1"
problems = []
def bad(m): problems.append(m)
def die():
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems[:40]: print(f"  - {p}", file=sys.stderr)
    sys.exit(1)

def kc(*args, stdin=None):
    p = subprocess.run(["kubectl", "--context", CTX, *args], input=stdin, capture_output=True, text=True)
    return p.returncode, p.stdout, p.stderr

# ------------------------------------------------------------------ CRD shape ----
rc, out, err = kc("get", "crd", CRD, "-o", "json")
crd = json.loads(out)
if crd["metadata"].get("labels", {}).get("course") != "platform-engineering":
    bad("the CRD must carry the label course=platform-engineering (teardown and the course find it by label)")
s = crd["spec"]
if s["scope"] != "Namespaced": bad("WebService must be namespaced: it belongs to a team's namespace")
if s["names"]["kind"] != "WebService": bad("the kind must be WebService")
if "ws" not in s["names"].get("shortNames", []): bad("kubectl get ws should work: add the short name ws")
vers = [v for v in s["versions"] if v["name"] == "v1alpha1" and v["served"] and v["storage"]]
if not vers:
    bad("version v1alpha1 must exist, be served, and be the storage version"); die()
root = vers[0]["schema"]["openAPIV3Schema"]
spec = root.get("properties", {}).get("spec")
if not spec:
    bad("the schema has no spec"); die()

def preserves(node):
    if not isinstance(node, dict): return False
    if node.get("x-kubernetes-preserve-unknown-fields"): return True
    kids = list(node.get("properties", {}).values())
    if isinstance(node.get("items"), dict): kids.append(node["items"])
    if isinstance(node.get("additionalProperties"), dict): kids.append(node["additionalProperties"])
    return any(preserves(k) for k in kids)
def leaves(node):
    if node.get("properties"):
        return sum(leaves(v) for v in node["properties"].values())
    if node.get("type") == "array" and isinstance(node.get("items"), dict):
        return leaves(node["items"])
    return 1
if preserves(spec):
    bad("spec (or a field inside it) preserves unknown fields: the API must say exactly what a developer can set")
n = leaves(spec)
if n > 8:
    bad(f"spec has {n} leaf fields; the budget is 8. Every field is something developers must learn and the platform must support forever")
if "image" not in spec.get("required", []):
    bad("spec.image must be required")
if problems: die()

# ------------------------------------------------------ dry runs: refuse/accept ----
DIG = "sha256:" + "ab" * 32
def ws(name, ns, spec):
    return json.dumps({"apiVersion": GV, "kind": "WebService", "metadata": {"name": name, "namespace": ns}, "spec": spec})
def dry(spec, name="dry-run"):
    return kc("create", "--dry-run=server", "--validate=strict", "-o", "json", "-f", "-",
              stdin=ws(name, "m15-l02-payments", spec))

accept = [
    ("a digest-pinned image", {"image": f"registry.example.com/team/app@{DIG}"}),
    ("a tagged image", {"image": "registry.example.com/team/app:1.2.3"}),
    ("a registry with a port and a tag", {"image": "registry.example.com:5000/team/app:v2"}),
    ("every field set", {"image": "registry.example.com/team/app:1.0", "port": 9000, "tier": "critical", "size": "l", "exposure": "public"}),
]
refuse = [
    ("no image", {"port": 8080}),
    ("an image tagged latest", {"image": "registry.example.com/team/app:latest"}),
    ("an image with no tag or digest", {"image": "registry.example.com/team/app"}),
    ("an image with no tag, on a registry with a port", {"image": "registry.example.com:5000/team/app"}),
    ("port 80 (privileged ports are not allowed)", {"image": "registry.example.com/team/app:1.0", "port": 80}),
    ("port 70000", {"image": "registry.example.com/team/app:1.0", "port": 70000}),
    ("tier gold", {"image": "registry.example.com/team/app:1.0", "tier": "gold"}),
    ("size xl", {"image": "registry.example.com/team/app:1.0", "size": "xl"}),
    ("exposure world", {"image": "registry.example.com/team/app:1.0", "exposure": "world"}),
    ("an unknown field spec.replicas", {"image": "registry.example.com/team/app:1.0", "replicas": 3}),
    ("an unknown field spec.securityContext", {"image": "registry.example.com/team/app:1.0", "securityContext": {"privileged": True}}),
]
for what, sp in accept:
    rc, out, err = dry(sp)
    if rc != 0: bad(f"{what}: refused, should be accepted: {err.strip()[:200]}")
for what, sp in refuse:
    rc, out, err = dry(sp)
    if rc == 0: bad(f"{what}: accepted, should be refused")
rc, out, err = dry({"image": "registry.example.com/team/app:1.0"})
if rc != 0:
    bad(f"a WebService with only an image was refused: {err.strip()[:200]}")
else:
    got = json.loads(out)["spec"]
    want = {"port": 8080, "tier": "standard", "size": "s", "exposure": "internal"}
    for k, v in want.items():
        if got.get(k) != v:
            bad(f"default: with only an image set, spec.{k} is stored as {got.get(k)!r}; the platform default is {v!r}")
if problems: die()

# ---------------------------------------------------------- render the samples ----
SIZES = {"s": ("100m", "128Mi"), "m": ("250m", "512Mi"), "l": ("1", "2Gi")}
TIERS = {"critical": (3, 10, True), "standard": (2, 5, True), "batch": (1, 3, False)}
UNITS = {"": 1, "m": Decimal("0.001"), "k": 10**3, "M": 10**6, "G": 10**9, "T": 10**12,
         "Ki": 2**10, "Mi": 2**20, "Gi": 2**30, "Ti": 2**40}
def qty(v):
    m = re.fullmatch(r"([0-9.]+)([a-zA-Z]*)", str(v))
    if not m or m.group(2) not in UNITS: return None
    return Decimal(m.group(1)) * UNITS[m.group(2)]

def sel_match(sel, labels):
    if sel is None: return False
    for k, v in (sel.get("matchLabels") or {}).items():
        if labels.get(k) != v: return False
    for e in sel.get("matchExpressions") or []:
        k, op, vals = e.get("key"), e.get("operator"), e.get("values") or []
        if op == "In" and labels.get(k) not in vals: return False
        if op == "NotIn" and k in labels and labels[k] in vals: return False
        if op == "Exists" and k not in labels: return False
        if op == "DoesNotExist" and k in labels: return False
    return True

def np_allows(np, target_ns, pod_labels, port, port_names, peer_ns_labels, peer_pod_labels, peer_same_ns):
    s = np.get("spec", {})
    if not sel_match(s.get("podSelector", {}), pod_labels): return None   # policy doesn't select the pod
    if "Ingress" not in s.get("policyTypes", ["Ingress"]): return True
    for rule in s.get("ingress") or []:
        ports = rule.get("ports")
        if ports:
            ok = False
            for p in ports:
                pp = p.get("port")
                if pp is None or pp == port or (isinstance(pp, str) and port_names.get(pp) == port): ok = True
            if not ok: continue
        frm = rule.get("from")
        if not frm: return True
        for peer in frm:
            if "ipBlock" in peer: continue
            nss, pods = peer.get("namespaceSelector"), peer.get("podSelector")
            if nss is None:
                if peer_same_ns and sel_match(pods or {}, peer_pod_labels): return True
            elif sel_match(nss, peer_ns_labels) and (pods is None or sel_match(pods, peer_pod_labels)):
                return True
    return False

def run_render(doc):
    p = subprocess.run([RENDER], input=json.dumps(doc), capture_output=True, text=True, timeout=60)
    return p.returncode, p.stdout, p.stderr

nsobj = {}
for ns in ("m15-l02-payments", "m15-l02-search", "m15-l02-gateway", "m15-l02-orphan"):
    nsobj[ns] = json.loads(kc("get", "namespace", ns, "-o", "json")[1])
def nslabels(ns): return nsobj[ns]["metadata"].get("labels", {})

samples = ["ledger-api", "ledger-worker", "search-web", "indexer"]
for f in samples + ["stray"]:
    rc, out, err = kc("apply", "--server-side", "-f", f"{DIR}/samples/{f}.yaml")
    if rc != 0:
        bad(f"samples/{f}.yaml was refused by your CRD: {err.strip()[:200]}")
if problems: die()

def check(name, ns, wsobj, items):
    sp = wsobj["spec"]; team = nslabels(ns).get("platform.example.dev/team")
    where = f"{ns}/{name}"
    kinds = {}
    for it in items:
        if not isinstance(it, dict) or "kind" not in it:
            bad(f"{where}: an item in the List is not a Kubernetes object"); return
        kinds.setdefault(it["kind"], []).append(it)
    want = {"Deployment", "Service", "HorizontalPodAutoscaler", "NetworkPolicy"}
    mn, mx, pdb = TIERS[sp["tier"]]
    if pdb: want.add("PodDisruptionBudget")
    if set(kinds) != want or any(len(v) != 1 for v in kinds.values()):
        bad(f"{where} (tier {sp['tier']}): expected exactly one each of {sorted(want)}, got {sorted(it['kind'] for it in items)}"); return
    for it in items:
        md = it.get("metadata", {}); k = it["kind"]
        if md.get("name") != name: bad(f"{where}: the {k} must be named {name}")
        if md.get("namespace") != ns: bad(f"{where}: the {k} must set metadata.namespace {ns}")
        lb = md.get("labels") or {}
        for lk, lv in (("app.kubernetes.io/name", name), ("app.kubernetes.io/managed-by", "webservice-renderer"),
                       ("platform.example.dev/team", team)):
            if lb.get(lk) != lv: bad(f"{where}: the {k} needs label {lk}={lv}")
        refs = md.get("ownerReferences") or []
        if not any(r.get("apiVersion") == GV and r.get("kind") == "WebService" and r.get("name") == name
                   and r.get("uid") == wsobj["metadata"]["uid"] and r.get("controller") is True for r in refs):
            bad(f"{where}: the {k} needs a controller ownerReference to its WebService (apiVersion, kind, name, uid, controller: true)")
    d = kinds["Deployment"][0]; ds = d.get("spec", {})
    tpl = ds.get("template", {}); pl = (tpl.get("metadata") or {}).get("labels") or {}
    ps = tpl.get("spec", {})
    if "replicas" in ds: bad(f"{where}: the Deployment sets spec.replicas; the HPA owns the replica count, and every re-render would fight it")
    if not sel_match(ds.get("selector"), pl) or (ds.get("selector") or {}).get("matchLabels", {}).get("app.kubernetes.io/name") != name:
        bad(f"{where}: the Deployment selector must select its own pod labels, including app.kubernetes.io/name={name}")
    for lk, lv in (("app.kubernetes.io/name", name), ("platform.example.dev/team", team)):
        if pl.get(lk) != lv: bad(f"{where}: pods need label {lk}={lv}")
    cs = ps.get("containers") or []
    if len(cs) != 1 or cs[0].get("name") != "app":
        bad(f"{where}: pods run exactly one container, named app"); return
    c = cs[0]
    if c.get("image") != sp["image"]: bad(f"{where}: the container image must be exactly spec.image")
    names = {p.get("name"): p.get("containerPort") for p in c.get("ports") or [] if p.get("name")}
    if sp["port"] not in [p.get("containerPort") for p in c.get("ports") or []]:
        bad(f"{where}: the container must declare containerPort {sp['port']}")
    for pr in ("readinessProbe", "livenessProbe"):
        p = c.get(pr) or {}
        h = p.get("httpGet") or p.get("tcpSocket") or {}
        port = h.get("port")
        if isinstance(port, str): port = names.get(port)
        if port != sp["port"]: bad(f"{where}: the container needs a {pr} (httpGet or tcpSocket) on port {sp['port']}")
    psc, csc = ps.get("securityContext") or {}, c.get("securityContext") or {}
    if not (psc.get("runAsNonRoot") is True or csc.get("runAsNonRoot") is True):
        bad(f"{where}: pods must run as non-root (runAsNonRoot: true)")
    if "RuntimeDefault" not in ((psc.get("seccompProfile") or {}).get("type"), (csc.get("seccompProfile") or {}).get("type")):
        bad(f"{where}: pods need seccompProfile type RuntimeDefault")
    if csc.get("allowPrivilegeEscalation") is not False: bad(f"{where}: the container needs allowPrivilegeEscalation: false")
    if csc.get("readOnlyRootFilesystem") is not True: bad(f"{where}: the container needs readOnlyRootFilesystem: true")
    if "ALL" not in ((csc.get("capabilities") or {}).get("drop") or []): bad(f"{where}: the container must drop ALL capabilities")
    if ps.get("automountServiceAccountToken") is not False:
        bad(f"{where}: pods must not mount a service account token (automountServiceAccountToken: false)")
    res = c.get("resources") or {}
    cpu, mem = SIZES[sp["size"]]
    rq, lm = res.get("requests") or {}, res.get("limits") or {}
    if qty(rq.get("cpu")) != qty(cpu) or qty(rq.get("memory")) != qty(mem):
        bad(f"{where}: size {sp['size']} means requests cpu {cpu} and memory {mem}")
    if qty(lm.get("memory")) != qty(mem): bad(f"{where}: the memory limit must equal the memory request ({mem})")
    if "cpu" in lm: bad(f"{where}: the platform sets no CPU limit (throttling hurts latency; requests drive scheduling)")
    spread = ps.get("topologySpreadConstraints") or []
    has_spread = any(t.get("topologyKey") == "kubernetes.io/hostname" and t.get("maxSkew") == 1
                     and sel_match(t.get("labelSelector"), pl) for t in spread)
    if sp["tier"] == "critical" and not has_spread:
        bad(f"{where}: critical services spread across nodes (topologySpreadConstraints on kubernetes.io/hostname, maxSkew 1, selecting its pods)")
    svc = kinds["Service"][0].get("spec", {})
    if svc.get("type", "ClusterIP") != "ClusterIP": bad(f"{where}: the Service must be ClusterIP; exposure is the gateway's job")
    sports = svc.get("ports") or []
    if len(sports) != 1 or sports[0].get("port") != 80 or sports[0].get("targetPort") not in (sp["port"], *[k for k, v in names.items() if v == sp["port"]]):
        bad(f"{where}: the Service exposes port 80 to targetPort {sp['port']}")
    if not svc.get("selector") or not all(pl.get(k) == v for k, v in svc["selector"].items()):
        bad(f"{where}: the Service selector must match the pods")
    h = kinds["HorizontalPodAutoscaler"][0]
    if h.get("apiVersion") != "autoscaling/v2": bad(f"{where}: use autoscaling/v2 for the HPA")
    hs = h.get("spec", {})
    tr = hs.get("scaleTargetRef") or {}
    if tr.get("kind") != "Deployment" or tr.get("name") != name: bad(f"{where}: the HPA must target Deployment {name}")
    if hs.get("minReplicas") != mn or hs.get("maxReplicas") != mx:
        bad(f"{where}: tier {sp['tier']} scales between {mn} and {mx} replicas")
    mets = hs.get("metrics") or []
    if not any(m.get("type") == "Resource" and (m.get("resource") or {}).get("name") == "cpu"
               and ((m.get("resource") or {}).get("target") or {}).get("averageUtilization") == 70 for m in mets):
        bad(f"{where}: the HPA scales on CPU averageUtilization 70")
    if pdb:
        p = kinds["PodDisruptionBudget"][0].get("spec", {})
        if p.get("maxUnavailable") != 1 or "minAvailable" in p: bad(f"{where}: the PDB allows maxUnavailable 1")
        if not sel_match(p.get("selector"), pl): bad(f"{where}: the PDB selector must match the pods")
    np = kinds["NetworkPolicy"][0]
    other = "m15-l02-search" if ns == "m15-l02-payments" else "m15-l02-payments"
    cases = [
        ("a pod in its own namespace", nslabels(ns), {"app.kubernetes.io/name": "client"}, True, True),
        ("a pod in the other team's namespace", nslabels(other), {"app.kubernetes.io/name": "client"}, False, False),
        ("a pod in a namespace with no team", nslabels("m15-l02-orphan"), {"app.kubernetes.io/name": "client"}, False, False),
        ("the ingress gateway", nslabels("m15-l02-gateway"), {"app.kubernetes.io/name": "gateway"}, False, sp["exposure"] == "public"),
    ]
    for what, nl, podl, same, want in cases:
        got = np_allows(np, ns, pl, sp["port"], names, nl, podl, same)
        if got is None:
            bad(f"{where}: the NetworkPolicy does not select the service's pods"); break
        if got != want:
            bad(f"{where} (exposure {sp['exposure']}): the NetworkPolicy {'allows' if got else 'blocks'} {what} on port {sp['port']}; it should {'allow' if want else 'block'} it")

rendered = {}
for f in samples:
    ns = {"ledger-api": "m15-l02-payments", "ledger-worker": "m15-l02-payments"}.get(f, "m15-l02-search")
    wsobj = json.loads(kc("-n", ns, "get", "webservice", f, "-o", "json")[1])
    doc = {"webService": wsobj, "namespace": nsobj[ns]}
    rc, out, err = run_render(doc)
    if rc != 0:
        bad(f"{ns}/{f}: the renderer exited {rc}: {err.strip()[:300]}"); continue
    try:
        lst = json.loads(out)
        items = lst["items"]
        assert lst.get("kind") == "List" and isinstance(items, list)
    except Exception:
        bad(f"{ns}/{f}: the renderer's stdout is not a JSON List with items"); continue
    rc2, out2, _ = run_render(doc)
    if out2 != out: bad(f"{ns}/{f}: two renders of the same input differ; the output must be deterministic")
    check(f, ns, wsobj, items)
    rendered[f] = (ns, out)
if problems: die()

# the orphan: no team label, so the renderer must refuse
wsobj = json.loads(kc("-n", "m15-l02-orphan", "get", "webservice", "stray", "-o", "json")[1])
rc, out, err = run_render({"webService": wsobj, "namespace": nsobj["m15-l02-orphan"]})
if rc == 0:
    bad("m15-l02-orphan/stray: its namespace has no team label, so the renderer must refuse it (exit non-zero) rather than create unowned objects")
elif not err.strip():
    bad("m15-l02-orphan/stray: refused, but with nothing on stderr; tell the developer why")

# apply for real
for f, (ns, out) in rendered.items():
    path = os.path.join(TMP, f + ".json")
    open(path, "w").write(out)
    rc, o, err = kc("apply", "--server-side", "--field-manager=webservice-renderer", "--force-conflicts", "-f", path)
    if rc != 0: bad(f"{ns}/{f}: the API server refused the rendered objects: {err.strip()[:300]}")
if problems: die()

# garbage collection
kc("-n", "m15-l02-payments", "delete", "webservice", "ledger-worker", "--wait=true")
deadline = time.time() + 60
left = None
while time.time() < deadline:
    rc, out, _ = kc("-n", "m15-l02-payments", "get", "deploy,svc,hpa,networkpolicy", "-l",
                    "app.kubernetes.io/name=ledger-worker", "-o", "name")
    left = out.split()
    if not left: break
    time.sleep(2)
if left:
    bad(f"after deleting WebService ledger-worker, these were not garbage-collected within 60s: {' '.join(left)}")
if problems: die()
PY
rc=$?
[ $rc = 0 ] || fail "the WebService API or renderer does not meet the contract (list above)."
pass "the WebService API is small and strict, and every rendered service meets platform policy and is cleaned up with its owner."
