#!/usr/bin/env bash
# l03 verify. Part A (offline) models what the GKE Gateway controller and the
# load balancer would do with the manifests in work/: which GatewayClass
# builds which load balancer, whether the route attaches, where each request
# in requirements.json goes, whether each backend's health check would pass,
# and whether the VPC firewall and NetworkPolicy let Google's probers and
# proxies reach the pods. Part B (k3d, only when the Gateway API CRDs are
# installed) validates the Kubernetes objects with a server-side dry run, so
# the API server's own schema checks run too. Nothing is created.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "Python's yaml module is missing (pip install pyyaml, or apt install python3-yaml)."
WORK="$DRILL_DIR/work"
[ -d "$WORK" ] || fail "work/ is missing. Run ./setup.sh first."

echo "Part A: what the load balancer would do"
python3 - "$DRILL_DIR" <<'PY'
import glob, ipaddress, json, os, sys
import yaml

root = sys.argv[1]
work = os.path.join(root, "work")
req = json.load(open(os.path.join(root, "requirements.json")))
app = json.load(open(os.path.join(root, "app-contract.json")))
problems = []
def bad(m): problems.append(m)

docs = []
for f in sorted(glob.glob(os.path.join(work, "*.yaml")) + glob.glob(os.path.join(work, "*.yml"))):
    try:
        docs += [d for d in yaml.safe_load_all(open(f)) if d]
    except yaml.YAMLError as e:
        print(f"  {os.path.basename(f)} is not valid YAML: {e}"); sys.exit(1)
def objs(kind):
    return [d for d in docs if d.get("kind") == kind]
def ns_of(d):
    return (d.get("metadata") or {}).get("namespace", "default")
def name_of(d):
    return (d.get("metadata") or {}).get("name")

# ---- Gateway and class
gw = [g for g in objs("Gateway") if name_of(g) == req["gateway"]["name"] and ns_of(g) == req["gateway"]["namespace"]]
if len(gw) != 1:
    print("  the Gateway infra/external is missing (don't rename it)."); sys.exit(1)
gw = gw[0]
cls = (gw.get("spec") or {}).get("gatewayClassName")
if cls != "gke-l7-global-external-managed":
    if str(cls).endswith("-mc"):
        bad("Gateway: this is a multi-cluster class: it needs a fleet, a config cluster and ServiceImport backends, none of which this single-cluster setup has.")
    else:
        bad("Gateway: this class doesn't build the load balancer the requirements ask for.")
listeners = {l.get("name"): l for l in (gw.get("spec") or {}).get("listeners") or []}
nslabels = {name_of(n): ((n.get("metadata") or {}).get("labels") or {}) for n in objs("Namespace")}

def host_match(pattern, host):
    if pattern is None:
        return True
    if pattern.startswith("*."):
        return host.endswith(pattern[1:]) and host.count(".") > pattern.count(".") - 1 and host != pattern[2:]
    return pattern == host

def ns_allowed(listener, route_ns):
    ar = ((listener.get("allowedRoutes") or {}).get("namespaces") or {})
    frm = ar.get("from", "Same")
    if frm == "All":
        return True
    if frm == "Same":
        return route_ns == ns_of(gw)
    if frm == "Selector":
        sel = ar.get("selector") or {}
        labels = nslabels.get(route_ns, {})
        for k, v in (sel.get("matchLabels") or {}).items():
            if labels.get(k) != v:
                return False
        for e in sel.get("matchExpressions") or []:
            k, op, vals = e.get("key"), e.get("operator"), e.get("values") or []
            if op == "In" and labels.get(k) not in vals: return False
            if op == "NotIn" and labels.get(k) in vals: return False
            if op == "Exists" and k not in labels: return False
            if op == "DoesNotExist" and k in labels: return False
        return True
    return False

# ---- Routes: attachment
attached = []   # (route, listener)
for r in objs("HTTPRoute"):
    rns = ns_of(r)
    for pr in (r.get("spec") or {}).get("parentRefs") or []:
        if pr.get("kind", "Gateway") != "Gateway" or pr.get("group", "gateway.networking.k8s.io") != "gateway.networking.k8s.io":
            continue
        if pr.get("name") != name_of(gw) or pr.get("namespace", rns) != ns_of(gw):
            bad(f"HTTPRoute {rns}/{name_of(r)}: a parentRef points at a Gateway that doesn't exist; the route is not attached.")
            continue
        cands = [listeners[pr["sectionName"]]] if pr.get("sectionName") in listeners else \
                ([] if pr.get("sectionName") else list(listeners.values()))
        if not cands:
            bad(f"HTTPRoute {rns}/{name_of(r)}: its parentRef names a listener the Gateway doesn't have.")
        for l in cands:
            if pr.get("port") not in (None, l.get("port")):
                continue
            if not ns_allowed(l, rns):
                bad(f"HTTPRoute {rns}/{name_of(r)}: the listener '{l.get('name')}' doesn't accept routes from namespace {rns} (status would be NotAllowedByListeners).")
                continue
            rh = (r.get("spec") or {}).get("hostnames") or []
            if rh and not any(host_match(l.get("hostname"), h) or (l.get("hostname") is None) for h in rh):
                bad(f"HTTPRoute {rns}/{name_of(r)}: none of its hostnames fit the listener's hostname.")
                continue
            attached.append((r, l))

# ---- Backends
svcs = {(ns_of(s), name_of(s)): s for s in objs("Service")}
deps = {(ns_of(d), name_of(d)): d for d in objs("Deployment")}

def resolve(rns, br):
    """-> (service key, container port) or an error string"""
    if br.get("kind", "Service") != "Service" or br.get("group", "") not in ("", None):
        return "backendRef is not a Service"
    bns = br.get("namespace", rns)
    if bns != rns:
        return "backendRef in another namespace (needs a ReferenceGrant; keep backends in the route's namespace)"
    s = svcs.get((bns, br.get("name")))
    if not s:
        return f"Service {bns}/{br.get('name')} doesn't exist"
    for p in (s.get("spec") or {}).get("ports") or []:
        if p.get("port") == br.get("port"):
            tp = p.get("targetPort", p.get("port"))
            if isinstance(tp, str):
                sel = (s.get("spec") or {}).get("selector") or {}
                for d in deps.values():
                    if ns_of(d) == bns and all(((d["spec"]["template"]["metadata"].get("labels") or {}).get(k) == v) for k, v in sel.items()):
                        for c in d["spec"]["template"]["spec"]["containers"]:
                            for cp in c.get("ports") or []:
                                if cp.get("name") == tp:
                                    tp = cp.get("containerPort")
            return ((bns, br.get("name")), tp)
    return f"Service {bns}/{br.get('name')} has no port {br.get('port')}"

def seg_prefix(prefix, path):
    p = prefix.rstrip("/")
    return p == "" or path == p or path.startswith(p + "/")

# ---- Requests
used_backends = set()
for q in req["requests"]:
    best = None   # (rank, backend result)
    for r, l in attached:
        if not host_match(l.get("hostname"), q["host"]):
            continue
        rh = (r.get("spec") or {}).get("hostnames") or []
        if rh and q["host"] not in rh and not any(h.startswith("*.") and host_match(h, q["host"]) for h in rh):
            continue
        for rule in (r.get("spec") or {}).get("rules") or []:
            for m in rule.get("matches") or [{"path": {"type": "PathPrefix", "value": "/"}}]:
                pth = m.get("path") or {"type": "PathPrefix", "value": "/"}
                t, v = pth.get("type", "PathPrefix"), pth.get("value", "/")
                if t == "Exact":
                    ok, rank = q["path"] == v, (2, len(v))
                elif t == "PathPrefix":
                    ok, rank = seg_prefix(v, q["path"]), (1, len(v))
                else:
                    bad(f"HTTPRoute {ns_of(r)}/{name_of(r)}: path match type '{t}' is not one this lab's model (or the API) accepts here.")
                    ok = False
                if ok and (best is None or rank > best[0]):
                    brs = rule.get("backendRefs") or []
                    best = (rank, resolve(ns_of(r), brs[0]) if len(brs) == 1 else "rules need exactly one backendRef here")
    label = f"GET http://{q['host']}{q['path']}"
    if best is None:
        if q["backend"] is not None:
            bad(f"{label}: no route matches; the load balancer answers 404.")
        continue
    if q["backend"] is None:
        bad(f"{label}: should not be served, but a route matches it.")
        continue
    res = best[1]
    if isinstance(res, str):
        bad(f"{label}: the matching rule's backend can't be resolved ({res}); the load balancer answers 500.")
        continue
    if res[0][1] != q["backend"]:
        bad(f"{label}: goes to {res[0][1]}, should go to {q['backend']}.")
        continue
    used_backends.add(res)

# ---- Health checks, firewall, NetworkPolicy for every backend that serves traffic
hcp = objs("HealthCheckPolicy")
fw = json.load(open(os.path.join(work, "firewall.json")))
srcs = [ipaddress.ip_network(c) for c in req["healthCheckSources"]]

def fw_allows(port):
    if fw.get("disabled") or fw.get("direction", "INGRESS") != "INGRESS":
        return False
    if any(not any(s.subnet_of(ipaddress.ip_network(r)) for r in fw.get("sourceRanges") or []) for s in srcs):
        return False
    tags = fw.get("targetTags")
    if tags and app["cluster"]["nodeNetworkTag"] not in tags:
        return False
    for a in fw.get("allowed") or []:
        if a.get("IPProtocol") not in ("tcp", "all"):
            continue
        ports = a.get("ports")
        if not ports:
            return True
        for p in ports:
            lo, _, hi = str(p).partition("-")
            if int(lo) <= port <= int(hi or lo):
                return True
    return False

def pod_labels(svc):
    sel = (svc.get("spec") or {}).get("selector") or {}
    for d in deps.values():
        lab = d["spec"]["template"]["metadata"].get("labels") or {}
        if ns_of(d) == ns_of(svc) and all(lab.get(k) == v for k, v in sel.items()):
            return lab
    return {}

def selects(sel, labels):
    for k, v in (sel.get("matchLabels") or {}).items():
        if labels.get(k) != v: return False
    for e in sel.get("matchExpressions") or []:
        k, op, vals = e.get("key"), e.get("operator"), e.get("values") or []
        if op == "In" and labels.get(k) not in vals: return False
        if op == "NotIn" and labels.get(k) in vals: return False
        if op == "Exists" and k not in labels: return False
        if op == "DoesNotExist" and k in labels: return False
    return True

def np_allows(ns, labels, src, port):
    pols = [p for p in objs("NetworkPolicy") if ns_of(p) == ns and selects((p.get("spec") or {}).get("podSelector") or {}, labels)
            and "Ingress" in ((p.get("spec") or {}).get("policyTypes") or ["Ingress"])]
    if not pols:
        return True
    for p in pols:
        for rule in (p.get("spec") or {}).get("ingress") or []:
            froms = rule.get("from")
            src_ok = not froms or any(
                "ipBlock" in f and src.subnet_of(ipaddress.ip_network(f["ipBlock"]["cidr"]))
                and not any(src.overlaps(ipaddress.ip_network(x)) for x in f["ipBlock"].get("except") or [])
                for f in froms)
            ports = rule.get("ports")
            port_ok = not ports or any(pp.get("protocol", "TCP") == "TCP" and pp.get("port") in (port, None) for pp in ports)
            if src_ok and port_ok:
                return True
    return False

for (key, cport) in sorted(used_backends):
    ns, name = key
    pols = [p for p in hcp if ((p.get("spec") or {}).get("targetRef") or {}).get("name") == name
            and ((p.get("spec") or {}).get("targetRef") or {}).get("kind") == "Service"]
    here = [p for p in pols if ns_of(p) == ns]
    if pols and not here:
        bad(f"backend {name}: its HealthCheckPolicy isn't in the Service's namespace, so it doesn't apply.")
    cfg_path, cfg_port, interval, timeout = "/", cport, 5, 5
    if len(here) > 1:
        bad(f"backend {name}: more than one HealthCheckPolicy targets it.")
    if here:
        d = (here[0].get("spec") or {}).get("default") or {}
        interval, timeout = d.get("checkIntervalSec", 5), d.get("timeoutSec", 5)
        c = d.get("config") or {}
        h = c.get("httpHealthCheck") or {}
        if c.get("type") != "HTTP":
            bad(f"backend {name}: the app speaks plain HTTP; the health check type should match.")
        cfg_path = h.get("requestPath", "/")
        spec_ = h.get("portSpecification", "USE_FIXED_PORT")
        cfg_port = cport if spec_ == "USE_SERVING_PORT" else h.get("port", 80)
    if timeout > interval:
        bad(f"backend {name}: the health check is invalid (timeoutSec must not exceed checkIntervalSec); the controller rejects the policy.")
    status = app.get(name, {}).get("responses", {}).get(cfg_path)
    if cfg_port != app.get(name, {}).get("containerPort"):
        bad(f"backend {name}: health checks probe a port the pods don't listen on; every endpoint UNHEALTHY, 502s.")
    elif status != 200:
        bad(f"backend {name}: health check GET {cfg_path} returns {status or 'nothing useful'}; every endpoint UNHEALTHY, 502s.")
    if not fw_allows(cport):
        bad(f"backend {name}: the VPC firewall drops Google's probes and proxy traffic to the pods' port; every endpoint UNHEALTHY.")
    labels = pod_labels(svcs[key])
    for s in srcs:
        if not np_allows(ns, labels, s, cport):
            bad(f"backend {name}: NetworkPolicy drops traffic from {s} to the pods; endpoints flap or stay UNHEALTHY.")

for p in dict.fromkeys(problems):
    print("  " + p)
sys.exit(1 if problems else 0)
PY
a_rc=$?
[ $a_rc -eq 0 ] && info "model: OK"

echo "Part B: server-side validation (k3d)"
b_rc=0
if ! command -v kubectl >/dev/null 2>&1 || ! kc get --raw /readyz >/dev/null 2>&1; then
    info "skipped: cluster '$DRILL_KUBE_CONTEXT' not reachable (part A still grades)"
elif ! kc get crd httproutes.gateway.networking.k8s.io >/dev/null 2>&1; then
    info "skipped: the Gateway API CRDs are not installed on the cluster"
elif [ "$(kc get ns m09-l03 -o jsonpath='{.status.phase}' 2>/dev/null)" != "Active" ]; then
    unrunnable "namespace m09-l03 is missing or still terminating; run ./teardown.sh, wait, then ./setup.sh."
else
    # Every Kubernetes object except Namespaces and GKE's own CRDs, re-homed into
    # m09-l03 so the dry run has a namespace to target. Nothing is persisted.
    out=$(python3 - "$WORK" <<'PY' | kc apply --dry-run=server -n m09-l03 -f - 2>&1
import glob, os, sys, yaml
skip = {"Namespace", "HealthCheckPolicy", "GCPBackendPolicy", "GCPGatewayPolicy"}
out = []
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.y*ml"))):
    for d in yaml.safe_load_all(open(f)):
        if not d or d.get("kind") in skip:
            continue
        d.setdefault("metadata", {})["namespace"] = "m09-l03"
        out.append(d)
print(yaml.safe_dump_all(out))
PY
    )
    if [ $? -ne 0 ]; then
        b_rc=1
        info "the API server rejects some objects:"
        grep -i -E 'error|invalid|unsupported' <<<"$out" | sed 's/^/    /' | head -n 10
    else
        info "server dry run: OK ($(grep -c 'created\|configured\|unchanged' <<<"$out") objects)"
    fi
fi

[ $a_rc -eq 0 ] && [ $b_rc -eq 0 ] && pass "every request routes correctly, every backend would be healthy, and the API server accepts the objects"
fail "the load balancer would not serve the store correctly yet."
