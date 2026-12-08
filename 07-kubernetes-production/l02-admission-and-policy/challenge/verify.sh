#!/usr/bin/env bash
# l02 verify: sends good and bad Pods and Deployments to the API server (server-side dry
# run, plus one real Deployment for the UPDATE case) and checks what admission does with
# each: denied with a message naming the rule, admitted with a warning, or admitted
# silently. It never reads your policy expressions; any set of policies that behaves as
# the contract says passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq

APPS=m07-l02-apps
SYS=m07-l02-system
SANDBOX=m07-l02-sandbox
for ns in $APPS $SYS $SANDBOX; do
    kc get namespace "$ns" >/dev/null 2>&1 || fail "namespace $ns does not exist. Run ./setup.sh first."
done
kc -n $SYS get configmap allowed-registries >/dev/null 2>&1 \
    || fail "the platform parameter ConfigMap $SYS/allowed-registries is gone. Run ./teardown.sh && ./setup.sh."

# Every policy object in play must be findable by teardown.
unlabelled=$(kc get validatingadmissionpolicies,validatingadmissionpolicybindings -o json \
    | jq -r '.items[] | select(.metadata.name | startswith("m07-l02-")) | select(.metadata.labels.course != "platform-engineering") | .metadata.name')
[ -z "$unlabelled" ] || fail "these m07-l02 policy objects are missing the label course=platform-engineering: $unlabelled"
n=$(kc get validatingadmissionpolicies -o name | grep -c "/m07-l02-" || true)
[ "$n" -ge 1 ] || fail "no ValidatingAdmissionPolicy named m07-l02-... exists."

# Policy changes reach the API server through its watch cache; give a fresh apply a moment.
sleep 3

# ---- is this API server resolving policy parameters at all? --------------------------
# setup.sh installed a tiny platform policy (manifests/canary.yaml) whose parameter we
# change here. If the API server doesn't see the change, grading your parameterised
# policy would be unfair, so stop with NOT RUNNABLE.
kc get validatingadmissionpolicy m07-l02-canary >/dev/null 2>&1 && kc -n $SANDBOX get configmap canary-param >/dev/null 2>&1 \
    || unrunnable "the platform self-test policy m07-l02-canary is missing. Run ./teardown.sh && ./setup.sh."
probe_name="p$(date +%s)$RANDOM"
kc -n $SANDBOX patch configmap canary-param --type merge -p "{\"data\":{\"blocked\":\"$probe_name\"}}" >/dev/null
seen=no
for _ in $(seq 1 20); do
    out=$(printf '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"%s","labels":{"m07-l02-canary":"probe"}}}' "$probe_name" \
          | kc -n $SANDBOX create --dry-run=server -f - -o name 2>&1)
    grep -q "canary-blocked=$probe_name" <<<"$out" && { seen=yes; break; }
    sleep 1
done
[ $seen = yes ] || unrunnable "this API server is not resolving ValidatingAdmissionPolicy parameters, or not seeing changes to them (self-test said: $(tail -1 <<<"$out" | cut -c1-160)). This is the cluster, not your policy. It has been seen on k3s after policies that use parameters were deleted; restart the control plane (k3d cluster stop practice && k3d cluster start practice), then ./teardown.sh && ./setup.sh."
FAILS=()

# ---- fixtures ----------------------------------------------------------------------
GOOD_POD='{
  "apiVersion": "v1", "kind": "Pod",
  "metadata": {"name": "verify-pod", "labels": {"app.kubernetes.io/name": "web", "team": "storefront"}},
  "spec": {
    "containers": [{
      "name": "web", "image": "registry.example.com/storefront/web:1.4.2",
      "resources": {"limits": {"cpu": "200m", "memory": "128Mi"}},
      "readinessProbe": {"httpGet": {"path": "/healthz", "port": 8080}}
    }]
  }
}'
GOOD_DEPLOY=$(jq -n --argjson pod "$GOOD_POD" '{
  apiVersion: "apps/v1", kind: "Deployment",
  metadata: {name: "verify-deploy", labels: $pod.metadata.labels},
  spec: {replicas: 0, selector: {matchLabels: {"app.kubernetes.io/name": "web"}},
         template: {metadata: {labels: $pod.metadata.labels}, spec: $pod.spec}}
}')

# try <ns> <json> -> sets RC and OUT (stdout+stderr)
try() {
    OUT=$(printf '%s' "$2" | kc -n "$1" apply --dry-run=server -f - 2>&1); RC=$?
}
# Mutate the pod spec of a fixture: for a Pod it's .spec, for a Deployment .spec.template.spec
podspec_path() { [ "$(jq -r .kind <<<"$1")" = Pod ] && echo '.spec' || echo '.spec.template.spec'; }
mutate() { # <fixture json> <jq filter using $s as the pod spec path, applied with getpath/setpath>
    local p; p=$(podspec_path "$1")
    jq -c "$p |= ($2)" <<<"$1"
}

expect_deny() { # <desc> <ns> <json> <word the message must contain>
    try "$2" "$3"
    if [ $RC -eq 0 ]; then
        FAILS+=("$1 in $2 was ADMITTED; it must be denied")
    elif ! grep -qi -- "$4" <<<"$OUT"; then
        FAILS+=("$1 in $2 was denied, but the message doesn't mention '$4': $(tail -1 <<<"$OUT")")
    fi
}
expect_allow() { # <desc> <ns> <json>
    try "$2" "$3"
    [ $RC -eq 0 ] || FAILS+=("$1 in $2 was denied; it must be admitted: $(tail -1 <<<"$OUT")")
}
expect_quiet() { # <desc> <ns> <json>: admitted, and no policy warning
    try "$2" "$3"
    if [ $RC -ne 0 ]; then FAILS+=("$1 in $2 was denied; it must be admitted: $(tail -1 <<<"$OUT")")
    elif grep -qi '^Warning' <<<"$OUT"; then FAILS+=("$1 in $2 drew a warning it shouldn't: $(grep -i '^Warning' <<<"$OUT" | head -1)")
    fi
}
expect_warn() { # <desc> <ns> <json> <word>
    try "$2" "$3"
    if [ $RC -ne 0 ]; then FAILS+=("$1 in $2 was denied; it must be admitted with a warning: $(tail -1 <<<"$OUT")")
    elif ! grep -i '^Warning' <<<"$OUT" | grep -qi -- "$4"; then FAILS+=("$1 in $2 was admitted with no warning mentioning '$4'")
    fi
}

DIGEST="registry.example.com/storefront/web@sha256:$(printf '%064d' 0 | tr 0 a)"

for kind in Pod Deployment; do
    if [ $kind = Pod ]; then G=$GOOD_POD; else G=$GOOD_DEPLOY; fi
    k=$(tr '[:upper:]' '[:lower:]' <<<"$kind")

    expect_quiet "a compliant $k" $APPS "$G"
    expect_quiet "a compliant $k pinned by digest" $APPS "$(mutate "$G" ".containers[0].image = \"$DIGEST\"")"

    expect_deny "a $k using :latest"     $APPS "$(mutate "$G" '.containers[0].image = "registry.example.com/storefront/web:latest"')" latest
    expect_deny "a $k with no image tag" $APPS "$(mutate "$G" '.containers[0].image = "registry.example.com/storefront/web"')" latest
    expect_deny "a $k whose init container uses :latest" $APPS \
        "$(mutate "$G" '.initContainers = [.containers[0] | .name = "init" | del(.readinessProbe) | .image = "registry.example.com/tools/migrate:latest"]')" latest
    expect_deny "a $k from Docker Hub"   $APPS "$(mutate "$G" '.containers[0].image = "docker.io/library/nginx:1.27"')" registry
    expect_deny "a $k from a look-alike registry host" $APPS "$(mutate "$G" '.containers[0].image = "registry.example.com.attacker.test/web:1.0"')" registry
    expect_deny "a $k with a hostPath volume" $APPS \
        "$(mutate "$G" '.volumes = [{"name": "logs", "hostPath": {"path": "/var/log"}}]')" hostPath
    expect_deny "a $k with no memory limit" $APPS "$(mutate "$G" 'del(.containers[0].resources.limits.memory)')" limit
    expect_deny "a $k with no limits at all" $APPS "$(mutate "$G" 'del(.containers[0].resources)')" limit
    expect_deny "a $k whose init container has no limits" $APPS \
        "$(mutate "$G" '.initContainers = [.containers[0] | .name = "init" | del(.readinessProbe) | del(.resources)]')" limit
    expect_deny "a $k without the team label" $APPS "$(jq -c 'del(.metadata.labels.team)' <<<"$G")" label
    expect_deny "a $k without the app.kubernetes.io/name label" $APPS \
        "$(jq -c 'del(.metadata.labels["app.kubernetes.io/name"])' <<<"$G")" label
    expect_warn "a $k with no readiness probe" $APPS "$(mutate "$G" 'del(.containers[0].readinessProbe)')" readiness

    # Exempt system namespace and the unmanaged sandbox: nothing applies.
    ugly=$(mutate "$(jq -c 'del(.metadata.labels.team)' <<<"$G")" \
        '.containers[0].image = "docker.io/library/nginx:latest" | del(.containers[0].resources) | del(.containers[0].readinessProbe) | .volumes = [{"name": "logs", "hostPath": {"path": "/var/log"}}]')
    expect_quiet "a $k breaking every rule" $SYS "$ugly"
    expect_quiet "a $k breaking every rule" $SANDBOX "$ugly"
done

# A Deployment whose pod template lacks the labels, though the Deployment has them.
expect_deny "a deployment whose pod template has no team label" $APPS \
    "$(jq -c 'del(.spec.template.metadata.labels.team)' <<<"$GOOD_DEPLOY")" label

# UPDATE is covered too: create a compliant Deployment for real, then try to change it.
kc -n $APPS delete deployment verify-deploy --ignore-not-found >/dev/null 2>&1
if printf '%s' "$GOOD_DEPLOY" | kc -n $APPS apply -f - >/dev/null 2>&1; then
    OUT=$(kc -n $APPS set image deployment/verify-deploy web=registry.example.com/storefront/web:latest --dry-run=server 2>&1); RC=$?
    [ $RC -ne 0 ] || FAILS+=("updating a running Deployment's image to :latest was ADMITTED; updates must be checked too")
    kc -n $APPS delete deployment verify-deploy --ignore-not-found >/dev/null 2>&1
else
    FAILS+=("could not create the compliant Deployment verify-deploy in $APPS")
fi

# The registry list comes from the parameter, not from the policy text.
TOOL=$(mutate "$GOOD_POD" '.containers[0].image = "ghcr.io/example/tool:2.0"')
expect_deny "a pod from ghcr.io/example/ (not yet allowed)" $APPS "$TOOL" registry
orig=$(kc -n $SYS get configmap allowed-registries -o jsonpath='{.data.prefixes}')
kc -n $SYS patch configmap allowed-registries --type merge \
    -p "{\"data\":{\"prefixes\":\"${orig},ghcr.io/example/\"}}" >/dev/null
allowed=no
for _ in $(seq 1 15); do
    try $APPS "$TOOL"; [ $RC -eq 0 ] && { allowed=yes; break; }; sleep 1
done
kc -n $SYS patch configmap allowed-registries --type merge -p "{\"data\":{\"prefixes\":\"${orig}\"}}" >/dev/null
[ $allowed = yes ] || FAILS+=("after adding ghcr.io/example/ to $SYS/allowed-registries, its images were still denied: read the list from the parameter")

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} admission check(s) failed (above)."
fi
pass "every rule denies (or warns) as specified, on create and update, Pods and Deployments; exemptions and parameters work"
