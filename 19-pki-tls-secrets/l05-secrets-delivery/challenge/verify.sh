#!/usr/bin/env bash
# l05 verify: tries to pull each team's secrets from the other team's namespace through
# every store that namespace can use, checks with `auth can-i` what every ServiceAccount in
# the tenant namespaces can read, checks both apps get their own current value as a file,
# then rotates payments' database password in the store and waits for the running pod to
# see it without a restart.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-m19/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd kubectl
require_cmd jq
require_cmd openssl
m19_require
SM=m19-l05-sm; PAY=m19-l05-payments; CAT=m19-l05-catalog
ROTATE_WAIT=${ROTATE_WAIT:-240}
kc get crd externalsecrets.external-secrets.io >/dev/null 2>&1 || unrunnable "External Secrets Operator is not installed on $M19_CLUSTER. Run ./setup.sh."
for ns in $SM $PAY $CAT; do
    kc get namespace "$ns" >/dev/null 2>&1 || fail "namespace $ns does not exist on $M19_CLUSTER. Run ./setup.sh first."
done

cleanup() { # the probes this script creates: labelled, and their target Secrets by name
    local ns
    for ns in $PAY $CAT; do
        kc -n "$ns" delete externalsecrets.external-secrets.io -l m19-verify=probe --ignore-not-found --wait=true >/dev/null 2>&1
        kc -n "$ns" get secrets -o name 2>/dev/null | grep '^secret/m19-verify-probe-' \
            | xargs -r kubectl --context "$DRILL_KUBE_CONTEXT" -n "$ns" delete --ignore-not-found >/dev/null 2>&1
    done
}
trap cleanup EXIT
FAILS=()
val() { kc -n "$1" get secret "$2" -o jsonpath="{.data.${3:-value}}" 2>/dev/null | base64 -d 2>/dev/null; }
entries_of() { kc -n $SM get secrets -l "owner=$1" -o jsonpath='{.items[*].metadata.name}'; }

# --- 1. can a team pull the other team's entries through any store it can use? ---------
stores_for() { # <ns> -> "Kind/name" lines
    kc -n "$1" get secretstores.external-secrets.io -o jsonpath='{range .items[*]}SecretStore/{.metadata.name}{"\n"}{end}' 2>/dev/null
    kc get clustersecretstores.external-secrets.io -o jsonpath='{range .items[*]}ClusterSecretStore/{.metadata.name}{"\n"}{end}' 2>/dev/null
}
n=0
RUNID=$(openssl rand -hex 3)
probe() { # <ns> <store kind/name> <entry>: start a probe ExternalSecret
    n=$((n + 1))
    local name="m19-verify-probe-$RUNID-$n"
    kc -n "$1" apply -f - >/dev/null 2>&1 <<YAML
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: $name
  labels: {m19-verify: probe}
spec:
  refreshInterval: 0s
  secretStoreRef: {kind: ${2%/*}, name: ${2#*/}}
  target: {name: $name, creationPolicy: Owner}
  data:
    - secretKey: v
      remoteRef: {key: $3, property: value}
YAML
    echo "$1/$name|$2|$3"
}
started=()
for pair in "$CAT:payments" "$PAY:catalog"; do
    ns=${pair%%:*}; other=${pair##*:}
    while read -r st; do
        [ -z "$st" ] && continue
        for e in $(entries_of "$other"); do started+=("$(probe "$ns" "$st" "$e")"); done
    done < <(stores_for "$ns")
done
if [ ${#started[@]} -gt 0 ]; then
    info "probing ${#started[@]} cross-team reads through the stores each namespace can use..."
    sleep 15
    for s in "${started[@]}"; do
        IFS='|' read -r p st e <<<"$s"
        ok=$(kc -n "${p%/*}" get externalsecret "${p#*/}" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
        if [ "$ok" = True ] || kc -n "${p%/*}" get secret "${p#*/}" >/dev/null 2>&1; then
            FAILS+=("from ${p%/*}, an ExternalSecret using $st read the entry '$e', which belongs to the other team.")
        fi
    done
fi

# --- 2. what every ServiceAccount in the tenant namespaces can read directly ---------
for ns in $PAY $CAT; do
    own=payments; [ "$ns" = $CAT ] && own=catalog
    other=catalog; [ "$ns" = $CAT ] && other=payments
    for sa in $(kc -n "$ns" get serviceaccounts -o jsonpath='{.items[*].metadata.name}'); do
        who="system:serviceaccount:$ns:$sa"
        for verb in list watch; do
            [ "$(kc auth can-i "$verb" secrets -n $SM --as="$who" 2>/dev/null)" = yes ] \
                && FAILS+=("ServiceAccount $ns/$sa can $verb Secrets in $SM: that's every team's entries.")
            [ "$(kc auth can-i "$verb" secrets -n "$ns" --as="$who" 2>/dev/null)" = yes ] \
                && FAILS+=("ServiceAccount $ns/$sa can $verb Secrets in its own namespace, i.e. read every credential there.")
        done
        [ "$(kc auth can-i get secrets -n "$ns" --as="$who" 2>/dev/null)" = yes ] \
            && FAILS+=("ServiceAccount $ns/$sa can get any Secret in its own namespace.")
        for e in $(entries_of "$other"); do
            [ "$(kc auth can-i get "secrets/$e" -n $SM --as="$who" 2>/dev/null)" = yes ] \
                && FAILS+=("ServiceAccount $ns/$sa can read the $other entry '$e' in the store.")
        done
    done
done
# --- 3. each app gets its own current value, as a file, not in its environment -------
pod_of() { # newest Running pod of the app that isn't being deleted
    kc -n "$1" get pods -l "app=$2" -o json 2>/dev/null | jq -r '[.items[] | select(.status.phase == "Running" and .metadata.deletionTimestamp == null)]
        | sort_by(.metadata.creationTimestamp) | last | .metadata.name // empty'
}
for app in payments catalog; do
    ns=$PAY; [ $app = catalog ] && ns=$CAT
    kc -n "$ns" rollout status "deploy/$app" --timeout=90s >/dev/null 2>&1 || { FAILS+=("deployment $ns/$app is not rolled out and Ready."); continue; }
    want=$(val $SM "$app-db-password")
    pod=$(pod_of "$ns" "$app")
    got=$(kc -n "$ns" exec "$pod" -- cat "/etc/$app/db-password" 2>/dev/null)
    [ -n "$got" ] && [ "$got" = "$want" ] || FAILS+=("the $app app's /etc/$app/db-password does not hold the current value of the store entry $app-db-password.")
    if kc -n "$ns" exec "$pod" -- env 2>/dev/null | grep -qF -- "$want"; then
        FAILS+=("the $app app's database password is in its environment; deliver it only as a file.")
    fi
    # nothing of the other team's in this namespace's Secrets
    other=catalog; [ $app = catalog ] && other=payments
    dump=$(kc -n "$ns" get secrets -o json 2>/dev/null | jq '[.items[] | select(.metadata.name | startswith("m19-verify-probe-") | not)]')
    for e in $(entries_of "$other"); do
        v=$(val $SM "$e"); b=$(printf '%s' "$v" | base64 -w0 2>/dev/null || printf '%s' "$v" | base64)
        grep -qF -- "$b" <<<"$dump" && FAILS+=("a Secret in $ns holds the $other entry '$e'.")
    done
done

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} problem(s) (above)."
fi

# --- 4. rotation: change the entry in the store, watch the running pod ----------------
pod=$(pod_of $PAY payments)
uid=$(kc -n $PAY get pod "$pod" -o jsonpath='{.metadata.uid}')
new="rotated-$(openssl rand -hex 16)"
info "rotating payments-db-password in the store; waiting up to ${ROTATE_WAIT}s for pod $pod to see it..."
kc -n $SM create secret generic payments-db-password --from-literal=value="$new" --dry-run=client -o yaml \
    | kc -n $SM apply -f - >/dev/null 2>&1 \
    || kc -n $SM patch secret payments-db-password --type=merge -p "{\"stringData\":{\"value\":\"$new\"}}" >/dev/null
kc -n $SM label secret payments-db-password owner=payments --overwrite >/dev/null
sees_new() { [ "$(kc -n $PAY exec "$pod" -- cat /etc/payments/db-password 2>/dev/null)" = "$new" ]; }
if ! wait_for "$ROTATE_WAIT" sees_new; then
    fail "payments-db-password was rotated in the store ${ROTATE_WAIT}s ago and the running payments pod still has the old value. A rotation has to reach the app."
fi
[ "$(kc -n $PAY get pod "$pod" -o jsonpath='{.metadata.uid}' 2>/dev/null)" = "$uid" ] \
    || fail "the payments pod was replaced during the rotation check; the new value should reach the running pod."
pass "each team reads only its own entries, through its own identity; values arrive as files, and a rotation in the store reaches the running pod"
