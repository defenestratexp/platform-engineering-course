#!/usr/bin/env bash
# l02 verify: renders chart/catalog with a set of values the teams in the ticket use, and
# installs it once for real. It checks rendered objects, error messages and the running
# release, never the template text: any chart that behaves as the contract says passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
require_cmd jq
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (pip install pyyaml, or your distro's python3-yaml)."
NS=m23-l02
CHART="$DRILL_DIR/chart/catalog"
hc() { helm --kube-context "$DRILL_KUBE_CONTEXT" -n "$NS" "$@"; }
kc get namespace "$NS" >/dev/null 2>&1 || unrunnable "namespace $NS does not exist. Run ./setup.sh first."
[ -f "$CHART/Chart.yaml" ] || fail "chart/catalog/Chart.yaml is missing."

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAILS=()

errline() { local l; l=$(grep -m1 -i 'error' <<<"$1"); [ -n "$l" ] || l=$(tail -1 <<<"$1"); cut -c1-200 <<<"$l"; }
# y2j: multi-document YAML on stdin -> a JSON array of the objects in it
y2j() { python3 -I -c 'import sys, yaml, json; print(json.dumps([d for d in yaml.safe_load_all(sys.stdin) if d]))'; }
# render <release> [helm template args...] -> sets RC, OUT (stderr+stdout), JSON (objects)
render() {
    local rel=$1; shift
    OUT=$(helm template "$rel" "$CHART" --namespace "$NS" "$@" 2>&1); RC=$?
    JSON='[]'
    [ $RC -eq 0 ] && JSON=$(helm template "$rel" "$CHART" --namespace "$NS" "$@" 2>/dev/null | y2j 2>/dev/null || echo '[]')
}
envval() { # envval <name> -> value of that env var in the web container of the rendered Deployment
    jq -r --arg n "$1" '.[] | select(.kind == "Deployment") | .spec.template.spec.containers[] | select(.name == "web") | .env[]? | select(.name == $n) | if has("value") then (.value | if type == "string" then "string:" + . else (type) + ":" + tostring end) else "ref" end' <<<"$JSON"
}

# ---- 1. lint ---------------------------------------------------------------------------
OUT=$(helm lint --strict "$CHART" 2>&1) || FAILS+=("helm lint --strict fails on the defaults: $(grep -E '\[(ERROR|WARNING)\]' <<<"$OUT" | head -2 | tr '\n' ' ')")

# ---- 2. feature flags: false means false, and env values are strings ----------------------
render web --set featureFlags.search=false --set featureFlags.recommendations=true
if [ $RC -ne 0 ]; then FAILS+=("rendering with featureFlags.search=false fails: $(errline "$OUT")")
else
    got=$(envval FEATURE_SEARCH); [ "$got" = "string:false" ] || FAILS+=("featureFlags.search=false renders FEATURE_SEARCH as '${got:-nothing}'; want the string \"false\"")
    got=$(envval FEATURE_RECOMMENDATIONS); [ "$got" = "string:true" ] || FAILS+=("featureFlags.recommendations=true renders FEATURE_RECOMMENDATIONS as '${got:-nothing}'; want the string \"true\"")
fi
render web
got=$(envval FEATURE_SEARCH); [ "$got" = "string:true" ] || FAILS+=("by default FEATURE_SEARCH renders as '${got:-nothing}'; want the string \"true\"")

# ---- 3. extra env vars ----------------------------------------------------------------------
cat >"$TMP/extra.yaml" <<'V'
extraEnv:
  - name: REGION
    value: europe-west1
  - name: CACHE_TTL
    value: "0300"
V
render web -f "$TMP/extra.yaml"
if [ $RC -ne 0 ]; then FAILS+=("rendering with two extraEnv entries fails: $(errline "$OUT")")
else
    got=$(envval REGION);    [ "$got" = "string:europe-west1" ] || FAILS+=("extraEnv REGION renders as '${got:-missing}' in the web container")
    got=$(envval CACHE_TTL); [ "$got" = "string:0300" ] || FAILS+=("extraEnv CACHE_TTL=\"0300\" renders as '${got:-missing}' in the web container")
    got=$(envval PUBLIC_URL); [ "$got" = ref ] || FAILS+=("with extraEnv set, PUBLIC_URL is no longer read from the ConfigMap")
fi

# ---- 4. publicURL may use the release name ------------------------------------------------
render shop
url=$(jq -r '.[] | select(.kind == "ConfigMap") | .data["public-url"] // empty' <<<"$JSON" | head -1)
[ "$url" = "https://shop.example.com" ] || FAILS+=("for release 'shop' the default config.publicURL renders as '${url:-nothing}'; want https://shop.example.com")

# ---- 5. long release names ------------------------------------------------------------------
LONG=storefront-europe-west1-blue-green-canary-primary-26
render "$LONG"
if [ $RC -ne 0 ]; then FAILS+=("rendering release '$LONG' fails: $(errline "$OUT")")
else
    bad=$(jq -r '.[] | .metadata.name as $n | select(($n | length) > 63 or ($n | test("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$") | not)) | "\(.kind)/\($n)"' <<<"$JSON")
    [ -z "$bad" ] || FAILS+=("release '$LONG' renders names that aren't valid DNS labels (max 63 chars): $(echo $bad)")
    badl=$(jq -r '[.[] | (.metadata.labels // {}), (.spec.selector.matchLabels // {}), (.spec.template.metadata.labels // {}) | to_entries[] | select((.value | tostring | length) > 63) | .key] | unique | join(", ")' <<<"$JSON")
    [ -z "$badl" ] || FAILS+=("release '$LONG' renders label values over 63 characters: $badl")
    if [ -z "$bad" ] && [ -z "$badl" ]; then
        DRY=$(helm template "$LONG" "$CHART" --namespace "$NS" 2>/dev/null | kc -n "$NS" apply --dry-run=server -f - 2>&1) \
            || FAILS+=("the API server rejects the objects for release '$LONG': $(tail -1 <<<"$DRY")")
    fi
fi

# ---- 6. bad input fails at render time, with a message that names the value ---------------
expect_render_error() { # <desc> <regex the message must match> <helm args...>
    local desc=$1 re=$2; shift 2
    render web "$@"
    if [ $RC -eq 0 ]; then FAILS+=("$desc renders without error; it must fail before anything reaches the cluster")
    elif ! grep -qiE -- "$re" <<<"$OUT"; then FAILS+=("$desc fails, but the error doesn't name the value: $(errline "$OUT")")
    fi
}
expect_render_error "an empty image.repository" 'image[./]repository' --set image.repository=
expect_render_error "replicaCount=three" 'replicaCount' --set-string replicaCount=three
expect_render_error "service.type=Loadbalancer (typo)" 'service[./]type' --set service.type=Loadbalancer
expect_render_error "featureFlags.search=\"no\" (a string, not a boolean)" 'featureFlags[./]search' --set-string featureFlags.search=no

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} rendering check(s) failed (above). verify.sh installs the chart only once these pass."
fi
info "rendering checks pass; installing release web for real"

# ---- 7. a real install ----------------------------------------------------------------------
hc uninstall web --wait >/dev/null 2>&1 || true
OUT=$(hc install web "$CHART" --set featureFlags.search=false -f "$TMP/extra.yaml" --wait --timeout 120s 2>&1) \
    || fail "helm install web failed: $(tail -2 <<<"$OUT")"
svc=$(kc -n "$NS" get svc -l app.kubernetes.io/instance=web -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
[ -n "$svc" ] || fail "release web created no Service labelled app.kubernetes.io/instance=web."
notes=$(hc get notes web 2>/dev/null)
grep -q "svc/$svc " <<<"$notes" || fail "the release notes don't tell users the real Service name ($svc). They say: $(grep -i port-forward <<<"$notes" | head -1)"
deploy=$(kc -n "$NS" get deploy -l app.kubernetes.io/instance=web -o jsonpath='{.items[0].metadata.name}')
pod=$(kc -n "$NS" get pods -l app.kubernetes.io/instance=web --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')
[ -n "$pod" ] || fail "no running pod for release web."
penv=$(kc -n "$NS" exec "$pod" -c web -- env 2>/dev/null)
grep -qx 'FEATURE_SEARCH=false' <<<"$penv" || fail "the running pod has $(grep FEATURE_SEARCH <<<"$penv" || echo 'no FEATURE_SEARCH'), want FEATURE_SEARCH=false"
grep -qx 'PUBLIC_URL=https://web.example.com' <<<"$penv" || fail "the running pod has $(grep PUBLIC_URL <<<"$penv" || echo 'no PUBLIC_URL'), want PUBLIC_URL=https://web.example.com"
hc uninstall web --wait >/dev/null 2>&1 || true

pass "chart/catalog renders, validates and installs as the contract says (deployment $deploy, service $svc)"
