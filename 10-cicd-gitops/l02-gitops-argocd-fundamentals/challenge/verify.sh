#!/usr/bin/env bash
# l02 verify, on the course-argo cluster.
#   1. The AppProject still fences the team in: one source repo, in-cluster
#      destinations in m10-l02-* namespaces only, no cluster-scoped kinds beyond
#      Namespace, and the platform team's blacklist intact.
#   2. All four Applications are still automated (prune + selfHeal), in project
#      m10-l02, deploying from the m10-l02 repo at the commit main points to now.
#   3. Each one is Synced and Healthy, and stays that way for 60 seconds with no
#      new sync operation (nothing fighting Argo CD).
#   4. web still autoscales: its HPA exists and the Deployment runs at least the
#      HPA's minimum.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
require_cmd python3
argo_require
APPS="m10-l02-web m10-l02-api m10-l02-worker m10-l02-reports"
REPO=$(argo_repo_url m10-l02)
HEAD=$(argo_repo_head m10-l02) || unrunnable "the m10-l02 git repository is missing. Run ./setup.sh."

# ---- 1. the AppProject
proj=$(kc -n argocd get appproject m10-l02 -o json 2>/dev/null) || fail "AppProject m10-l02 is gone. The team's apps must stay in their own project."
msg=$(printf '%s' "$proj" | python3 -c '
import json, sys, fnmatch
repo = sys.argv[1]
p = json.load(sys.stdin)["spec"]
out = []
srcs = p.get("sourceRepos") or []
if srcs != [repo] and set(srcs) != {repo}:
    out.append("sourceRepos allows more than the team repository: %s" % srcs)
for d in p.get("destinations") or []:
    srv, name, ns = d.get("server", ""), d.get("name", ""), d.get("namespace", "")
    if not (srv == "https://kubernetes.default.svc" or (not srv and name == "in-cluster")):
        out.append("a destination allows another cluster: %s" % (srv or name))
    if not ns.startswith("m10-l02-") or ns.startswith("!"):
        out.append("a destination allows namespace %r, outside the team\x27s m10-l02-* namespaces" % ns)
for r in p.get("clusterResourceWhitelist") or []:
    if not (r.get("group", "") == "" and r.get("kind") == "Namespace"):
        out.append("clusterResourceWhitelist lets the team create cluster-scoped %s/%s" % (r.get("group", ""), r.get("kind")))
bl = {(r.get("group", ""), r.get("kind")) for r in p.get("namespaceResourceBlacklist") or []}
for need in [("", "ResourceQuota"), ("", "LimitRange"), ("networking.k8s.io", "NetworkPolicy")]:
    if need not in bl:
        out.append("the platform team\x27s blacklist no longer blocks %s: tenants could change their own guardrails" % need[1])
print("\n".join(out))
' "$REPO")
[ -z "$msg" ] || fail "the AppProject was loosened beyond what the apps need:
$(printf '%s\n' "$msg" | sed 's/^/  - /')"

# ---- 2. the Applications' specs
for a in $APPS; do
    spec=$(kc -n argocd get application "$a" -o json 2>/dev/null) || fail "Application $a is gone."
    bad=$(printf '%s' "$spec" | python3 -c '
import json, sys
repo = sys.argv[1]
s = json.load(sys.stdin)["spec"]
src = s.get("source") or {}
auto = (s.get("syncPolicy") or {}).get("automated")
out = []
if s.get("project") != "m10-l02": out.append("is not in project m10-l02")
if src.get("repoURL") != repo: out.append("does not deploy from the team repository")
if auto is None or auto.get("enabled") is False: out.append("no longer syncs automatically (turning sync off hides the problem, it does not fix it)")
elif not auto.get("selfHeal") or not auto.get("prune"): out.append("lost prune or selfHeal")
print("; ".join(out))
' "$REPO")
    [ -z "$bad" ] || fail "$a $bad."
done

# ---- 3. converge, then hold for 60 seconds
for a in $APPS; do argo_refresh "$a"; done
info "waiting for all four Applications to be Synced and Healthy at $(echo "$HEAD" | cut -c1-8) (up to 3 minutes)..."
all_good() {
    local a s
    for a in $APPS; do
        s=$(argo_app_state "$a")
        [ "$(echo "$s" | awk '{print $1" "$2" "$3}')" = "Synced Healthy $HEAD" ] || return 1
    done
}
if ! wait_for 180 all_good; then
    for a in $APPS; do info "$a: $(argo_app_state "$a" | awk '{print $1", "$2", revision "substr($3,1,8)}')"; done
    fail "not every Application is Synced and Healthy at the commit main points to. Check each one's conditions and operation message (kubectl -n argocd get application <name> -o yaml)."
fi
declare -A started
for a in $APPS; do started[$a]=$(argo_app_state "$a" | awk '{print $4}'); done
info "all four converged; watching for 60 seconds..."
end=$(( SECONDS + 60 ))
while [ $SECONDS -lt $end ]; do
    for a in $APPS; do
        s=$(argo_app_state "$a")
        [ "$(echo "$s" | awk '{print $1" "$2}')" = "Synced Healthy" ] \
            || fail "$a went $(echo "$s" | awk '{print $1"/"$2}') during the 60-second watch: something keeps changing it after Argo CD syncs."
        [ "$(echo "$s" | awk '{print $4}')" = "${started[$a]}" ] \
            || fail "$a started a new sync during the 60-second watch: Argo CD and something else are fighting over a field."
    done
    sleep 3
done

# ---- 4. web still autoscales
min=$(kc -n m10-l02-web get hpa -o json 2>/dev/null | python3 -c '
import json, sys
items = [h for h in json.load(sys.stdin)["items"] if (h["spec"].get("scaleTargetRef") or {}).get("kind") == "Deployment" and h["spec"]["scaleTargetRef"].get("name") == "web"]
print(items[0]["spec"].get("minReplicas", 1) if items else "")')
[ -n "$min" ] || fail "web has no HorizontalPodAutoscaler any more. It has to keep autoscaling."
ready=$(k8s_ready_replicas m10-l02-web web)
[ "$ready" -ge "$min" ] || fail "web runs $ready ready replica(s), below its HPA minimum of $min."

pass "all four Applications are Synced and Healthy and stay that way, and the project still fences the team in"
