#!/usr/bin/env bash
# l03 verify, on the course-argo cluster. Two stages:
#
#   1. Now: every m10-l03-* Application is Synced and Healthy at the commit main
#      points to, and the ApplicationSet generated exactly one Application per
#      service directory (services/<dir>, directories starting with _ are not
#      services), named m10-l03-svc-<dir>, deploying to namespace m10-l03-<dir>
#      on this cluster.
#   2. A bootstrap from scratch (the disaster-recovery drill): it deletes the
#      root Application and everything it created, applies bootstrap/root.yaml
#      from git again, and waits for everything to converge. Then it checks the
#      order things happened in:
#        - the FeatureFlag resources exist, created after their CRD
#        - checkout's migration Job (db-migrate*) completed before checkout's
#          first ReplicaSet was created (no pod of the release ran on the old
#          schema), and checkout-config existed before that ReplicaSet too.
# Stage 2 takes a few minutes and leaves the same, freshly bootstrapped state.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
. "$DRILL_DIR/_l03_lib.sh"
require_cmd python3
argo_require
BARE=$(argo_repo_path m10-l03)
HEAD=$(argo_repo_head m10-l03) || unrunnable "the m10-l03 git repository is missing. Run ./setup.sh."
SERVICES=$(git --git-dir="$BARE" ls-tree -d --name-only "$HEAD" services/ 2>/dev/null | sed 's#^services/##' | grep -v '^_' | sort | tr '\n' ' ')
[ -n "$SERVICES" ] || fail "there are no service directories under services/ on main."

# Prints problems with the current state, one per line; nothing if it's right.
check_now() {
    { kc -n argocd get applications -o json; echo '%%%'; } 2>/dev/null | python3 -c '
import json, sys
head, services = sys.argv[1], sys.argv[2].split()
apps = json.loads(sys.stdin.read().split("%%%")[0])["items"]
mine = {a["metadata"]["name"]: a for a in apps if a["metadata"]["name"].startswith("m10-l03-")}
out = []
if "m10-l03-root" not in mine:
    out.append("there is no m10-l03-root Application")
for n, a in sorted(mine.items()):
    st = a.get("status") or {}
    sync, health = (st.get("sync") or {}).get("status"), (st.get("health") or {}).get("status")
    rev = (st.get("sync") or {}).get("revision", "")
    if (sync, health) != ("Synced", "Healthy") or rev != head:
        op = (st.get("operationState") or {}).get("message", "")
        conds = "; ".join(c.get("message", "") for c in st.get("conditions") or [])
        out.append("%s is %s/%s%s%s" % (n, sync, health, (" at another commit" if rev and rev != head else ""),
                   (": " + (conds or op)[:200]) if (conds or op) else ""))
gen = {n: a for n, a in mine.items() if any(o.get("kind") == "ApplicationSet" for o in a["metadata"].get("ownerReferences") or [])}
want = {"m10-l03-svc-" + s: s for s in services}
for n in sorted(set(gen) - set(want)):
    out.append("the ApplicationSet generated %s, which is not one of the services" % n)
for n in sorted(set(want) - set(gen)):
    out.append("no generated Application %s for services/%s" % (n, want[n]))
for n in sorted(set(want) & set(gen)):
    d = gen[n]["spec"].get("destination") or {}
    if d.get("namespace") != "m10-l03-" + want[n]:
        out.append("%s deploys to namespace %r, not m10-l03-%s" % (n, d.get("namespace"), want[n]))
    if not (d.get("server") == "https://kubernetes.default.svc" or (not d.get("server") and d.get("name") == "in-cluster")):
        out.append("%s deploys to another cluster" % n)
    src = gen[n]["spec"].get("source") or {}
    if src.get("path") != "services/" + want[n]:
        out.append("%s deploys path %r, not services/%s" % (n, src.get("path"), want[n]))
print("\n".join(out))
' "$HEAD" "$SERVICES"
}

for a in $(kc -n argocd get applications -o name 2>/dev/null | grep '/m10-l03-' | sed 's#.*/##'); do argo_refresh "$a"; done
info "stage 1: waiting for the m10-l03 Applications to settle at $(echo "$HEAD" | cut -c1-8) (up to 5 minutes)..."
now_ok() { [ -z "$(check_now)" ]; }
if ! wait_for 300 now_ok; then
    check_now | sed 's/^/  - /' >&2
    fail "the app-of-apps hasn't converged on main yet (stage 1). Fix it live first; the bootstrap test only runs once this passes."
fi

info "stage 2: bootstrap from scratch. Deleting everything m10-l03-root created..."
l03_wipe
[ -z "$(kc -n argocd get applications -o name 2>/dev/null | grep '/m10-l03-')" ] || unrunnable "could not remove the old m10-l03 Applications."
T0=$(date -u +%Y-%m-%dT%H:%M:%SZ)
info "re-applying bootstrap/root.yaml from main and waiting for convergence (up to 6 minutes)..."
git --git-dir="$BARE" show "$HEAD:bootstrap/root.yaml" | kc apply -f - >/dev/null 2>&1 \
    || fail "bootstrap/root.yaml on main can't be applied."
if ! wait_for 360 now_ok; then
    check_now | sed 's/^/  - /' >&2
    fail "a fresh bootstrap from bootstrap/root.yaml does not converge: the order things are created in still matters somewhere."
fi

# ---- the order things happened in
ord=$( {
    kc get crd featureflags.course.example.com -o json; echo '%%%'
    kc get featureflags.course.example.com -A -o json; echo '%%%'
    kc -n m10-l03-checkout get replicasets -l app=checkout -o json; echo '%%%'
    kc -n m10-l03-checkout get events -o json; echo '%%%'
    kc -n m10-l03-checkout get configmap checkout-config -o json
} 2>/dev/null | python3 -c '
import json, sys
t0 = sys.argv[1]
parts = sys.stdin.read().split("%%%")
def j(i):
    try: return json.loads(parts[i])
    except (ValueError, IndexError): return None
crd, ffs, rss, evs, cm = (j(i) for i in range(5))
out = []
if not crd:
    out.append("the FeatureFlag CRD is missing after the bootstrap")
elif not ffs or not ffs["items"]:
    out.append("no FeatureFlag resources exist after the bootstrap")
elif any(f["metadata"]["creationTimestamp"] < crd["metadata"]["creationTimestamp"] for f in ffs["items"]):
    out.append("a FeatureFlag was created before its CRD")
items = (rss or {}).get("items") or []
if not items:
    out.append("checkout has no ReplicaSet after the bootstrap")
else:
    first_rs = min(r["metadata"]["creationTimestamp"] for r in items)
    done = []
    for e in (evs or {}).get("items") or []:
        io = e.get("involvedObject") or {}
        if io.get("kind") == "Job" and str(io.get("name", "")).startswith("db-migrate") and e.get("reason") == "Completed":
            t = e.get("lastTimestamp") or e.get("firstTimestamp") or (e.get("eventTime") or "")[:19] + "Z"
            if t >= t0:
                done.append(t)
    if not done:
        out.append("no db-migrate Job completed during the bootstrap (it must run, and succeed, on every fresh install)")
    elif min(done) > first_rs:
        out.append("checkout pods started (ReplicaSet created %s) before the migration finished (%s): the release ran on the old schema" % (first_rs, min(done)))
    if not cm:
        out.append("checkout-config is missing")
    elif cm["metadata"]["creationTimestamp"] > first_rs:
        out.append("checkout pods started before checkout-config existed (their containers could not start until it did)")
print("\n".join(out))
' "$T0")
[ -z "$ord" ] || fail "the bootstrap converged, but in the wrong order:
$(printf '%s\n' "$ord" | sed 's/^/  - /')"
pass "the app-of-apps bootstraps from scratch in the right order, with one Application per service"
