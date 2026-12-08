#!/usr/bin/env bash
# l04 verify, on the course-argo cluster. It plays CI: it releases versions by
# changing newTag for image `checkout` in apps/checkout/kustomization.yaml on main
# and pushing, exactly as the release pipeline does, then watches what happens.
#
#   0. Argo CD shows m10-l04-checkout Synced and Healthy; checkout runs as an Argo
#      Rollouts canary (some setWeight below 100, and analysis), fully promoted.
#      If main still points at the known-bad 1.1.0 from an earlier run, it first
#      rolls main back to the running stable version.
#   1. Releases 1.1.0 (bad: its error rate is far above 5%). The rollout must abort
#      by itself within 4 minutes because an AnalysisRun failed, and every pod
#      left must be the previous stable version.
#   2. Releases a good version. It must go through the canary, with analysis that
#      passes, and be fully promoted within 5 minutes.
# Afterwards main has two new commits from this script: `git pull` in work/.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
. "$DRILL_DIR/_l04_lib.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (pip install pyyaml, or apt install python3-yaml)."
argo_require
kc get crd rollouts.argoproj.io >/dev/null 2>&1 || unrunnable "Argo Rollouts is not installed. Run ./setup.sh."
BARE=$(argo_repo_path m10-l04)
argo_repo_head m10-l04 >/dev/null || unrunnable "the m10-l04 git repository is missing. Run ./setup.sh."
KUST=apps/checkout/kustomization.yaml

head_tag() {
    git --git-dir="$BARE" show "refs/heads/main:$KUST" 2>/dev/null | python3 -c '
import sys, yaml
k = yaml.safe_load(sys.stdin) or {}
t = [i.get("newTag") for i in k.get("images") or [] if i.get("name") == "checkout"]
print(t[0] if len(t) == 1 and t[0] else "")'
}

# release <tag> <message>: commit newTag=<tag> to main, like the CI job does.
release() {
    local tmp; tmp=$(mktemp -d)
    git clone -q "$BARE" "$tmp/r" 2>/dev/null || { rm -rf "$tmp"; unrunnable "could not clone the m10-l04 repository."; }
    python3 - "$tmp/r/$KUST" "$1" <<'PY' || { rm -rf "$tmp"; fail "could not set newTag in $KUST: keep one images entry named checkout with a newTag."; }
import re, sys, yaml
path, tag = sys.argv[1], sys.argv[2]
src = open(path).read()
k = yaml.safe_load(src)
old = [i["newTag"] for i in k.get("images") or [] if i.get("name") == "checkout" and i.get("newTag")]
lines = [n for n, l in enumerate(src.splitlines()) if re.match(r"\s*newTag:\s*['\"]?%s['\"]?\s*$" % re.escape(str(old[0])), l)] if len(old) == 1 else []
if len(lines) != 1:
    sys.exit(1)
out = src.splitlines(keepends=True)
out[lines[0]] = re.sub(r"(newTag:\s*).*", r"\g<1>%s" % tag, out[lines[0]].rstrip("\n")) + "\n"
open(path, "w").write("".join(out))
PY
    (cd "$tmp/r" && _course_git commit -q -am "$2" && git push -q origin main) || { rm -rf "$tmp"; unrunnable "could not push to the m10-l04 repository."; }
    rm -rf "$tmp"
    argo_refresh "$L04_APP"
}

rollout_json() { kc -n "$L04_NS" get rollout checkout -o json 2>/dev/null; }

# "<phase> <abort> <stable-hash> <current-hash>"
rollout_state() {
    rollout_json | python3 -c '
import json, sys
s = json.load(sys.stdin).get("status") or {}
print(s.get("phase", "-"), str(bool(s.get("abort"))).lower(), s.get("stableRS", "-"), s.get("currentPodHash", "-"))' 2>/dev/null
}

# image tags of the checkout pods that exist now, sorted and unique
pod_tags() {
    local sel; sel=$(rollout_json | python3 -c '
import json, sys
m = json.load(sys.stdin)["spec"].get("selector", {}).get("matchLabels") or {}
print(",".join("%s=%s" % kv for kv in m.items()))' 2>/dev/null)
    [ -n "$sel" ] || return 1
    kc -n "$L04_NS" get pods -l "$sel" -o json | python3 -c '
import json, sys
tags = set()
for p in json.load(sys.stdin)["items"]:
    if p["metadata"].get("deletionTimestamp"): continue
    for c in p["spec"]["containers"]:
        tags.add(c["image"].rsplit(":", 1)[-1])
print(" ".join(sorted(tags)))'
}

# AnalysisRun phases created at or after $1, one per line
runs_since() {
    kc -n "$L04_NS" get analysisruns -o json 2>/dev/null | python3 -c '
import json, sys
t0 = sys.argv[1]
for r in json.load(sys.stdin)["items"]:
    if r["metadata"]["creationTimestamp"] >= t0:
        print(r.get("status", {}).get("phase", "Pending"))' "$1"
}

stable_tag() {
    local h; h=$(rollout_state | awk '{print $3}')
    kc -n "$L04_NS" get pods -l "rollouts-pod-template-hash=$h" -o jsonpath='{.items[0].spec.containers[0].image}' 2>/dev/null | sed 's/.*://'
}

# ---- 0. the shape of the thing, and a clean starting point
argo_refresh "$L04_APP"
at_head() { [ "$(argo_app_state "$L04_APP" | awk '{print $1" "$3}')" = "Synced $(argo_repo_head m10-l04)" ]; }
info "waiting for Argo CD to sync main to $L04_APP (up to 2 minutes)..."
wait_for 120 at_head || fail "$L04_APP is not Synced to the commit main points to (it is $(argo_app_state "$L04_APP" | awk '{print $1"/"$2}')). Check its conditions: kubectl -n argocd get application $L04_APP -o yaml"
rollout_json >/dev/null || fail "there is no Rollout named checkout in namespace $L04_NS (Argo CD may not have synced yet: check $L04_APP)."
shape=$(rollout_json | python3 -c '
import json, sys
r = json.load(sys.stdin)["spec"]
c = (r.get("strategy") or {}).get("canary")
out = []
if c is None:
    out.append("the Rollout does not use the canary strategy")
else:
    steps = c.get("steps") or []
    weights = [s["setWeight"] for s in steps if "setWeight" in s]
    if not any(0 < int(w) < 100 for w in weights):
        out.append("the canary never sends a partial share of the pods to the new version (no setWeight between 0 and 100)")
    if not c.get("analysis") and not any("analysis" in s for s in steps):
        out.append("the canary has no analysis, so nothing can decide on its own that a release is bad")
print("\n".join(out))')
[ -z "$shape" ] || fail "$shape."
dep=$(kc -n "$L04_NS" get deploy checkout -o jsonpath='{.spec.replicas}' 2>/dev/null || true)
[ -z "$dep" ] || [ "$dep" = "0" ] || fail "the old checkout Deployment still runs $dep replica(s) next to the Rollout."

if [ "$(head_tag)" = "$L04_BAD" ]; then
    st=$(stable_tag)
    [ -n "$st" ] && [ "$st" != "$L04_BAD" ] || fail "main points at $L04_BAD and there is no other stable version running to roll back to."
    info "main still points at the bad $L04_BAD (an earlier run?): rolling main back to the running stable $st"
    release "$st" "Roll back to $st"
fi
info "waiting for $L04_APP to be Synced and Healthy with the rollout fully promoted (up to 3 minutes)..."
settled() { argo_app_synced_healthy "$L04_APP" && [ "$(rollout_state | awk '{print $1}')" = Healthy ]; }
wait_for 180 settled || fail "before releasing anything: $L04_APP is $(argo_app_state "$L04_APP" | awk '{print $1"/"$2}') and the rollout is $(rollout_state | awk '{print $1}'). It must be Synced, Healthy and fully promoted."
STABLE=$(head_tag)
[ -n "$STABLE" ] || fail "can't read newTag for image checkout from $KUST on main."
GOOD=""
for v in $L04_GOOD; do [ "$v" != "$STABLE" ] && { GOOD=$v; break; }; done
info "stable: $STABLE. Releasing the bad $L04_BAD next, then the good $GOOD."

# ---- 1. the bad release must abort on its own
T1=$(date -u +%Y-%m-%dT%H:%M:%SZ)
release "$L04_BAD" "Release $L04_BAD"
aborted() { [ "$(rollout_state | awk '{print $2}')" = true ]; }
if ! wait_for 240 aborted; then
    fail "4 minutes after $L04_BAD was released the rollout has not aborted (it is $(rollout_state | awk '{print $1}')). A release this bad must be stopped by analysis, without anyone watching."
fi
runs_since "$T1" | grep -qx Failed || fail "the rollout aborted, but not because an AnalysisRun failed. Analysis should be what catches it."
only_stable() { [ "$(pod_tags)" = "$STABLE" ]; }
wait_for 90 only_stable || fail "after the abort, pods still run: $(pod_tags) (only $STABLE should be left)."
info "$L04_BAD was aborted by analysis; only $STABLE is running."

# ---- 2. a good release must go all the way
T2=$(date -u +%Y-%m-%dT%H:%M:%SZ)
release "$GOOD" "Release $GOOD"
promoted() {
    local s; s=$(rollout_state)
    [ "$(echo "$s" | awk '{print $1" "$2}')" = "Healthy false" ] \
        && [ "$(echo "$s" | awk '{print $3}')" = "$(echo "$s" | awk '{print $4}')" ] \
        && [ "$(pod_tags)" = "$GOOD" ] && argo_app_synced_healthy "$L04_APP"
}
if ! wait_for 300 promoted; then
    fail "5 minutes after $GOOD was released it is not fully promoted: rollout $(rollout_state | awk '{print $1", aborted="$2}'), pods running $(pod_tags)."
fi
runs=$(runs_since "$T2")
[ -n "$runs" ] || fail "$GOOD was promoted without any analysis running."
echo "$runs" | grep -qx Failed && fail "$GOOD was promoted even though one of its AnalysisRuns failed."
pass "the bad release was aborted by analysis and the good one went through the canary to 100% ($GOOD). Run git pull in work/."
