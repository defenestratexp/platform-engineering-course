#!/usr/bin/env bash
# l03 verify: looks for the credentials everywhere they can leak (ConfigMaps, pod logs,
# pod environments, pods that don't need them, ServiceAccount permissions, and the repo
# in work/manifests/, in plain text and base64), checks both credentials were replaced
# with new values, and checks each app still receives its own credential as a file.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd jq
require_cmd base64
NS=m07-l03
REPO="$DRILL_DIR/work/manifests"
LEAKED_API='demo-chk-4f1c9a77e2b04d55-NOTREAL'
LEAKED_DB='demo-orders-Pa55-7c1e93-NOTREAL'

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."
[ -d "$REPO" ] || fail "work/manifests/ is missing: it's the team's repo, keep it (fixed) there."

for d in checkout frontend orders; do
    kc -n "$NS" get deploy "$d" >/dev/null 2>&1 || fail "deployment $d is gone; the shop has to keep running."
    kc -n "$NS" rollout status "deploy/$d" --timeout=90s >/dev/null 2>&1 \
        || fail "deployment $d is not fully rolled out and Ready."
done

secret_val() { kc -n "$NS" get secret "$1" -o json 2>/dev/null | jq -r --arg k "$2" '.data[$k] // empty' | base64 -d 2>/dev/null; }
FAILS=()
API=$(secret_val checkout-api api-key)
DB=$(secret_val orders-db password)
if [ -z "$API" ]; then FAILS+=("there is no Secret checkout-api with key api-key in $NS")
elif [ "$API" = "$LEAKED_API" ]; then FAILS+=("checkout's API key is still the leaked value. A credential that has leaked is burned: replace it")
elif [ ${#API} -lt 16 ]; then FAILS+=("the new checkout API key is shorter than 16 characters"); fi
if [ -z "$DB" ]; then FAILS+=("there is no Secret orders-db with key password in $NS")
elif [ "$DB" = "$LEAKED_DB" ]; then FAILS+=("the orders database password is still the value that was committed to the repo. Replace it")
elif [ ${#DB} -lt 16 ]; then FAILS+=("the new orders database password is shorter than 16 characters"); fi

VALUES=("$LEAKED_API" "$LEAKED_DB")
[ -n "$API" ] && VALUES+=("$API")
[ -n "$DB" ] && VALUES+=("$DB")
# forms <value>: the value, and its base64 encodings with and without a trailing newline
forms() { printf '%s\n' "$1" "$(printf '%s' "$1" | base64 -w0)" "$(printf '%s\n' "$1" | base64 -w0)"; }
leaks_in() { # <description> <text>
    local v f
    for v in "${VALUES[@]}"; do
        while IFS= read -r f; do
            if [ -n "$f" ] && grep -qF -- "$f" <<<"$2"; then
                FAILS+=("a credential (or its base64) appears in $1"); return
            fi
        done < <(forms "$v")
    done
}

# 1. ConfigMaps
leaks_in "a ConfigMap in $NS" "$(kc -n "$NS" get configmaps -o json)"

# 2. What the running pods print and carry
pods=$(kc -n "$NS" get pods -o json | jq -c '[.items[] | select(.metadata.deletionTimestamp == null and .status.phase == "Running")]')
for p in $(jq -r '.[].metadata.name' <<<"$pods"); do
    leaks_in "the logs of pod $p" "$(kc -n "$NS" logs "$p" --all-containers 2>/dev/null)"
    leaks_in "the environment of pod $p" "$(kc -n "$NS" exec "$p" -- env 2>/dev/null)"
done

# 3. Only the app that needs a credential references it
refs=$(jq -r '.[] | .metadata.labels.app as $app |
    ([.spec.volumes[]? | .secret.secretName // empty, (.projected.sources[]?.secret.name // empty)]
     + [.spec.containers[], .spec.initContainers[]? | .env[]?.valueFrom.secretKeyRef.name // empty]
     + [.spec.containers[], .spec.initContainers[]? | .envFrom[]?.secretRef.name // empty])
    | unique[] | "\($app) \(.)"' <<<"$pods" | sort -u)
while read -r app sec; do
    [ -z "$app" ] && continue
    case "$sec" in
        checkout-api) [ "$app" = checkout ] || FAILS+=("pods of '$app' reference Secret checkout-api; only checkout needs it") ;;
        orders-db)    [ "$app" = orders ]   || FAILS+=("pods of '$app' reference Secret orders-db; only orders needs it") ;;
    esac
done <<<"$refs"

# 4. Each app gets its credential, current, as a file
pod_of() { jq -r --arg a "$1" '[.[] | select(.metadata.labels.app == $a)][0].metadata.name // empty' <<<"$pods"; }
cp_=$(pod_of checkout); op=$(pod_of orders)
got=$(kc -n "$NS" exec "$cp_" -- cat /etc/checkout/api-key 2>/dev/null)
[ -n "$got" ] && [ "$got" = "$API" ] || FAILS+=("checkout's /etc/checkout/api-key does not hold the current value of checkout-api/api-key")
got=$(kc -n "$NS" exec "$op" -- cat /etc/orders/db-password 2>/dev/null)
[ -n "$got" ] && [ "$got" = "$DB" ] || FAILS+=("orders' /etc/orders/db-password does not hold the current value of orders-db/password")

# 5. No ServiceAccount in the namespace can read Secrets through the API
for sa in $(kc -n "$NS" get serviceaccounts -o jsonpath='{.items[*].metadata.name}'); do
    for verb in get list watch; do
        if [ "$(kc auth can-i "$verb" secrets -n "$NS" --as="system:serviceaccount:$NS:$sa" 2>/dev/null)" = yes ]; then
            FAILS+=("ServiceAccount $sa can $verb Secrets in $NS: every pod running as it can read every credential")
        fi
    done
done

# 6. The repo
leaks_in "a file under work/manifests/" "$(cat "$REPO"/* "$REPO"/**/* 2>/dev/null)"
objs=$(kc apply --dry-run=client -o json -R -f "$REPO" 2>/dev/null) \
    || FAILS+=("work/manifests/ no longer parses: kubectl apply --dry-run=client -R -f work/manifests fails")
if [ -n "${objs:-}" ]; then
    withvals=$(jq -r '(if .kind == "List" then .items[] else . end) | select(.kind == "Secret")
        | select((.data // {} | length) > 0 or (.stringData // {} | length) > 0) | .metadata.name' <<<"$objs")
    [ -z "$withvals" ] || FAILS+=("the repo still holds Secret values (Secret: $withvals). Credentials don't belong in Git, encoded or not")
    for d in checkout frontend orders; do
        jq -e --arg d "$d" '[(if .kind == "List" then .items[] else . end) | select(.kind == "Deployment" and .metadata.name == $d)] | length > 0' <<<"$objs" >/dev/null \
            || FAILS+=("the repo no longer defines Deployment $d; the repo must still describe the app")
    done
    kc apply --dry-run=server -R -f "$REPO" >/dev/null 2>&1 \
        || FAILS+=("work/manifests/ does not apply cleanly (kubectl apply --dry-run=server -R -f work/manifests)")
fi

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" | sort -u >&2
    fail "credentials are still exposed or not delivered (above)."
fi
pass "both credentials are rotated, delivered as files only to the app that needs them, and appear nowhere else"
