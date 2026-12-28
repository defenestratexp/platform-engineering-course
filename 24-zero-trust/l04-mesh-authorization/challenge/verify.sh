#!/usr/bin/env bash
# l04 verify: makes real requests to the ledger from each caller and checks the answers,
# then asks the API server (server-side dry run, nothing is created) whether pods that
# leave the mesh would be admitted. It never reads your YAML.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../lib-zt/cluster.sh"
. "$DRILL_DIR/../../../lib/drill.sh"
zt_require
for ns in m24-l04 m24-l04-legacy; do
    kc get namespace "$ns" >/dev/null 2>&1 || unrunnable "namespace $ns does not exist on $ZT_CLUSTER. Run ./setup.sh first."
done
for d in m24-l04/ledger m24-l04/orders m24-l04/reports m24-l04/web m24-l04-legacy/legacy; do
    check_k8s_ready "${d%/*}" "${d#*/}" || unrunnable "deployment $d is not ready. The workloads aren't part of the fix; ./teardown.sh --keep-cluster && KEEP_WORK=1 ./setup.sh restores them."
done
for d in orders reports web ledger; do
    kc -n m24-l04 get pod -l "app=$d" -o jsonpath='{.items[0].spec.initContainers[*].name} {.items[0].spec.containers[*].name}' | grep -qw istio-proxy \
        || unrunnable "the $d pod has no istio-proxy sidecar. Don't change the workloads; restart them with kubectl rollout restart."
done

URL=http://ledger.m24-l04.svc.cluster.local
# call <ns/deploy> <GET|POST> <path> [header]: prints the body, "403", or "none" (no HTTP answer).
call() {
    local src=$1 method=$2 path=$3 hdr=${4:-} out args=(-q -O- -T 5)
    [ "$method" = POST ] && args+=(--post-data=amount=5)
    [ -n "$hdr" ] && args+=(--header "$hdr")
    out=$(kc -n "${src%%/*}" exec "deploy/${src#*/}" -c client -- wget "${args[@]}" "$URL$path" 2>&1)
    if grep -q 'HTTP/1.1 403' <<<"$out"; then echo 403
    elif grep -qE '^(balance: 1000|transferred|ok)$' <<<"$out"; then head -1 <<<"$out"
    elif grep -qE 'HTTP/1.1 [0-9]{3}' <<<"$out"; then grep -oE 'HTTP/1.1 [0-9]{3}' <<<"$out" | head -1
    else echo none; fi
}
FAILS=()
expect() { # want src method path [header] -- want is a body, 403, or none
    local want=$1; shift
    local got i
    for i in 1 2 3; do
        got=$(call "$@"); [ "$got" = "$want" ] && return 0; sleep 2
    done
    FAILS+=("$1 $2 $3${4:+ (with '$4')}: want '$want', got '$got'")
}

info "callers inside the mesh"
expect "balance: 1000" m24-l04/orders GET /balance
expect "transferred"   m24-l04/orders POST /transfer
expect "balance: 1000" m24-l04/reports GET /balance
expect 403             m24-l04/reports POST /transfer
expect 403             m24-l04/web GET /balance
expect 403             m24-l04/web POST /transfer "x-caller: orders"

info "a client outside the mesh (no sidecar, plain text)"
expect none m24-l04-legacy/legacy GET /balance
expect none m24-l04-legacy/legacy POST /transfer "x-caller: orders"

info "admission: workloads that would leave the mesh"
dry() { kc -n m24-l04 apply --dry-run=server -f - 2>&1; }
pod() { # name extra-metadata extra-spec
    printf 'apiVersion: v1\nkind: Pod\nmetadata:\n  name: %s\n  namespace: m24-l04\n%s\nspec:\n%s\n  containers:\n    - {name: c, image: "busybox:1.36.1", command: ["sleep", "60"]}\n' "$1" "$2" "$3"
}
out=$(pod verify-ok "" "" | dry)
grep -q 'created (server dry run)' <<<"$out" || FAILS+=("an ordinary pod in m24-l04 must still be admitted; the API server said: $(head -1 <<<"$out")")
out=$(pod verify-label "  labels: {sidecar.istio.io/inject: \"false\"}" "" | dry)
grep -q 'created (server dry run)' <<<"$out" && FAILS+=("a pod labelled sidecar.istio.io/inject=false was admitted to m24-l04 (it would run with no proxy, so no mTLS and no authorization in front of it)")
out=$(pod verify-annot "  annotations: {sidecar.istio.io/inject: \"false\"}" "" | dry)
grep -q 'created (server dry run)' <<<"$out" && FAILS+=("a pod annotated sidecar.istio.io/inject=false was admitted to m24-l04")
out=$(pod verify-hostnet "" "  hostNetwork: true" | dry)
grep -q 'created (server dry run)' <<<"$out" && FAILS+=("a hostNetwork pod was admitted to m24-l04 (the mesh can't intercept its traffic)")

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} check(s) failed (above)."
fi
pass "the ledger answers only the identities allowed to call it, plain text gets nothing, and pods can't opt out of the mesh"
