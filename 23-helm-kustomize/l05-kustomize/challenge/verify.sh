#!/usr/bin/env bash
# l05 verify: builds every overlay in app/ with `kubectl kustomize`, checks the rendered
# objects against the contract, then applies dev and prod to the cluster and checks what
# the pods serve. It reads only rendered output and cluster state, never your patches.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (pip install pyyaml, or your distro's python3-yaml)."
APP="$DRILL_DIR/app"
for ns in m23-l05-dev m23-l05-prod; do
    kc get namespace "$ns" >/dev/null 2>&1 || unrunnable "namespace $ns does not exist. Run ./setup.sh first."
done
FAILS=()

y2j() { python3 -I -c 'import sys, yaml, json; print(json.dumps([d for d in yaml.safe_load_all(sys.stdin) if d]))'; }
declare -A J
for env in dev staging prod; do
    out=$(kc kustomize "$APP/overlays/$env" 2>&1) || fail "kubectl kustomize app/overlays/$env fails: $(head -1 <<<"$out" | cut -c1-200)"
    J[$env]=$(y2j <<<"$out")
done
q() { jq -r "$2" <<<"${J[$1]}"; }
deploy='.[] | select(.kind == "Deployment" and (.metadata.name | test("api")))'
norm() { sed -E 's#^(docker\.io/)?(library/)?##'; }

# ---- prod ---------------------------------------------------------------------------------
img=$(q prod "$deploy | .spec.template.spec.containers[] | select(.name == \"api\") | .image" | norm)
[ "$img" = "busybox:1.36.1" ] || FAILS+=("prod runs image '${img:-none}' in container api; prod is pinned to busybox:1.36.1")
names=$(q prod "$deploy | [.spec.template.spec.containers[].name] | join(\",\")")
[ "$names" = api ] || FAILS+=("prod's pod has containers [$names]; it should have exactly one, api")
lim=$(q prod "$deploy | .spec.template.spec.containers[] | select(.name == \"api\") | .resources.limits | \"\(.cpu)/\(.memory)\"")
[ "$lim" = "500m/128Mi" ] || FAILS+=("prod's api container has limits cpu/memory = $lim; want 500m/128Mi")
envs=$(q prod "$deploy | .spec.template.spec.containers[] | select(.name == \"api\") | [.env[]? | \"\(.name)=\(.value)\"] | sort | join(\" \")")
[ "$envs" = "APP_MODE=standard LOG_LEVEL=warn" ] || FAILS+=("prod's api env is [$envs]; want APP_MODE=standard LOG_LEVEL=warn")
dname=$(q prod "$deploy | .metadata.name")
hpa=$(q prod ".[] | select(.kind == \"HorizontalPodAutoscaler\") | \"\(.spec.scaleTargetRef.name)/\(.spec.minReplicas)\"")
[ "$hpa" = "$dname/3" ] || FAILS+=("prod should have an HPA for Deployment $dname with minReplicas 3; found '${hpa:-none}'")
wrongns=$(q prod '.[] | select(.metadata.namespace != "m23-l05-prod") | "\(.kind)/\(.metadata.name)"')
[ -z "$wrongns" ] || FAILS+=("these prod objects aren't in namespace m23-l05-prod: $(echo $wrongns)")

# ---- every overlay: config changes must roll the pods ---------------------------------------
for env in dev staging prod; do
    cm=$(q $env '.[] | select(.kind == "ConfigMap") | .metadata.name' | head -1)
    ref=$(q $env "$deploy | .spec.template.spec.volumes[]? | .configMap.name // empty" | head -1)
    if ! [[ "$cm" =~ ^api-site-[a-z0-9]{6,}$ ]]; then
        FAILS+=("$env's site ConfigMap is named '${cm:-missing}': with a fixed name, a content change doesn't change the pod template, so pods keep serving old pages")
    elif [ "$ref" != "$cm" ]; then
        FAILS+=("$env's Deployment mounts ConfigMap '$ref' but the overlay generates '$cm'")
    fi
done

# ---- dev and staging --------------------------------------------------------------------------
img=$(q dev "$deploy | .spec.template.spec.containers[] | select(.name == \"api\") | .image" | norm)
[ "$img" = "busybox:1.37" ] || FAILS+=("dev runs image '${img:-none}'; dev tracks busybox:1.37")
for env in dev staging; do
    n=$(q $env '[.[] | select(.kind == "HorizontalPodAutoscaler")] | length')
    [ "$n" = 0 ] || FAILS+=("$env has an HPA; only prod autoscales")
done

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} rendering check(s) failed (above). verify.sh applies to the cluster only once these pass."
fi
info "rendered overlays match the contract; applying dev and prod"

# ---- apply and look -------------------------------------------------------------------------
for env in dev prod; do
    ns=m23-l05-$env
    out=$(kc apply -k "$APP/overlays/$env" 2>&1) || fail "kubectl apply -k app/overlays/$env fails: $(grep -m1 -iE 'error|invalid' <<<"$out" | cut -c1-200)"
    kc -n "$ns" rollout status deploy/"$dname" --timeout=120s >/dev/null 2>&1 || fail "Deployment $ns/$dname did not finish rolling out."
    sleep 2
    pods=$(kc -n "$ns" get pods -o json | jq -r '.items[] | select(.metadata.deletionTimestamp == null and .status.phase == "Running") | .metadata.name')
    [ -n "$pods" ] || fail "no running pods in $ns."
    for p in $pods; do
        body=$(kc get --raw "/api/v1/namespaces/$ns/pods/http:$p:8080/proxy/" 2>/dev/null)
        grep -q "hello from $env" <<<"$body" || fail "pod $ns/$p serves '$(tr -d '\n' <<<"$body" | head -c 60)', not 'hello from $env'."
    done
done
pass "every overlay renders as specified, prod is pinned and sized, config changes roll pods, and dev and prod serve their own pages"
