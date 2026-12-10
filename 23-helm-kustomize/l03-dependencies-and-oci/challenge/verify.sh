#!/usr/bin/env bash
# l03 verify: pulls storefront 1.4.0 from the team's OCI registry, exactly as a consumer
# would, and renders the pulled archive several ways. It never looks at charts/ on disk:
# what counts is what was published.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd helm "Install Helm 3.14+ or 4.x (https://helm.sh/docs/intro/install/)."
require_cmd jq
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (pip install pyyaml, or your distro's python3-yaml)."
require_docker
[ -f "$DRILL_DIR/.state/registry" ] || unrunnable "no registry address in .state/registry. Run ./setup.sh first."
REG=$(cat "$DRILL_DIR/.state/registry")
check_http "http://$REG/v2/" 200 || unrunnable "the registry at $REG is not answering. ./teardown.sh && ./setup.sh"

VERSION=1.4.0
APPV=2.7.1
REF="oci://$REG/charts/storefront"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
FAILS=()

# ---- 1. published? ---------------------------------------------------------------------
OUT=$(cd "$TMP" && helm pull "$REF" --version "$VERSION" --plain-http 2>&1) \
    || fail "storefront $VERSION is not in the registry ($REF): $(tail -1 <<<"$OUT")"
TGZ="$TMP/storefront-$VERSION.tgz"
[ -f "$TGZ" ] || fail "helm pull did not produce storefront-$VERSION.tgz."
meta=$(helm show chart "$TGZ" 2>/dev/null | python3 -I -c 'import sys, yaml, json; print(json.dumps(yaml.safe_load(sys.stdin)))')
got=$(jq -r .appVersion <<<"$meta")
[ "$got" = "$APPV" ] || FAILS+=("the published chart's appVersion is '$got'; this release ships storefront $APPV")

y2j() { python3 -I -c 'import sys, yaml, json; print(json.dumps([d for d in yaml.safe_load_all(sys.stdin) if d]))'; }
render() { # render [helm template args...] -> RC, OUT, JSON (from the pulled archive, release "shop")
    OUT=$(helm template shop "$TGZ" "$@" 2>&1); RC=$?
    JSON='[]'; [ $RC -eq 0 ] && JSON=$(helm template shop "$TGZ" "$@" 2>/dev/null | y2j)
}
img_of() { jq -r --arg d "$1" '.[] | select(.kind == "Deployment" and .metadata.name == $d) | .spec.template.spec.containers[0].image' <<<"$JSON"; }

# ---- 2. defaults --------------------------------------------------------------------------
render
if [ $RC -ne 0 ]; then
    fail "the published chart does not render: $(grep -m1 -i error <<<"$OUT" || tail -1 <<<"$OUT")"
fi
got=$(img_of shop-storefront)
[ "$got" = "registry.example.com/shop/storefront:$APPV" ] || FAILS+=("by default the storefront image is '${got:-missing}'; want registry.example.com/shop/storefront:$APPV (tag follows appVersion unless image.tag is set)")
got=$(img_of shop-cache)
if [ -z "$got" ]; then FAILS+=("by default there is no cache Deployment (shop-cache): the cache is on unless cache.enabled is false")
else
    [ "$got" = "registry.example.com/library/redis:7.4" ] || FAILS+=("by default the cache image is '$got'; want it from the release's registry, registry.example.com")
    mem=$(jq -r '.[] | select(.kind == "Deployment" and .metadata.name == "shop-cache") | .spec.template.spec.containers[0].args | join(" ")' <<<"$JSON")
    grep -q -- '--maxmemory 64mb' <<<"$mem" || FAILS+=("the cache runs with '$mem'; the storefront's sessions need --maxmemory 64mb")
fi
addr=$(jq -r '.[] | select(.kind == "Deployment" and .metadata.name == "shop-storefront") | .spec.template.spec.containers[0].env[]? | select(.name == "CACHE_ADDR") | .value' <<<"$JSON")
[ "$addr" = "shop-cache:6379" ] || FAILS+=("by default the storefront's CACHE_ADDR is '${addr:-unset}'; want shop-cache:6379")

# ---- 3. cache switched off -----------------------------------------------------------------
render --set cache.enabled=false
if [ $RC -ne 0 ]; then FAILS+=("rendering with cache.enabled=false fails: $(grep -m1 -i error <<<"$OUT")")
else
    n=$(jq '[.[] | select(.metadata.name | test("cache"))] | length' <<<"$JSON")
    [ "$n" = 0 ] || FAILS+=("with cache.enabled=false the release still contains $n cache object(s)")
    addr=$(jq -r '.[] | select(.kind == "Deployment") | .spec.template.spec.containers[0].env[]? | select(.name == "CACHE_ADDR") | .value' <<<"$JSON")
    [ -z "$addr" ] || FAILS+=("with cache.enabled=false the storefront still gets CACHE_ADDR=$addr")
fi

# ---- 4. one switch for the registry ------------------------------------------------------
render --set global.imageRegistry=mirror.example.com
if [ $RC -ne 0 ]; then FAILS+=("rendering with global.imageRegistry=mirror.example.com fails: $(grep -m1 -i error <<<"$OUT")")
else
    off=$(jq -r '.[] | select(.kind == "Deployment") | .spec.template.spec.containers[].image | select(startswith("mirror.example.com/") | not)' <<<"$JSON")
    [ -z "$off" ] || FAILS+=("with global.imageRegistry=mirror.example.com these images still come from elsewhere: $(echo $off)")
fi

# ---- 5. an explicit tag wins ------------------------------------------------------------------
render --set image.tag=2.7.2-rc.1
got=$(img_of shop-storefront)
[ "${got##*:}" = "2.7.2-rc.1" ] || FAILS+=("with image.tag=2.7.2-rc.1 the storefront image is '${got:-missing}'")

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} check(s) on the published storefront $VERSION failed (above)."
fi
pass "storefront $VERSION is published with its dependencies and renders as the contract says"
