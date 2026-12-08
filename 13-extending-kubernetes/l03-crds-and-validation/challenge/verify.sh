#!/usr/bin/env bash
# l03 verify: installs work/crd.yaml (server-side apply), then sends TenantNamespace
# objects to the API server and checks what it does with each: most as server-side dry
# runs (nothing is stored), plus one real object for the update, status and printer-column
# cases. It never reads your schema; any CRD that makes the API server behave as the
# contract says passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd jq
require_kube

CRD=tenantnamespaces.l03.course.example.dev
RES=tenantnamespaces.l03.course.example.dev
F="$DRILL_DIR/work/crd.yaml"
[ -f "$F" ] || fail "work/crd.yaml does not exist. Run ./setup.sh first."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

# ---------------------------------------------------------------- the CRD itself ----
info "installing work/crd.yaml"
kc apply --server-side --force-conflicts -f "$F" >"$T/apply.out" 2>&1 \
    || { sed 's/^/    /' "$T/apply.out" | head -8 >&2; fail "the API server refused work/crd.yaml."; }
kc wait --for=condition=Established "crd/$CRD" --timeout=30s >/dev/null 2>&1 \
    || fail "CRD $CRD did not become Established: $(kc get crd "$CRD" -o json | jq -c '[.status.conditions[]? | {type,status,message}]')"
c=$(kc get crd "$CRD" -o json)
[ "$(jq -r '.metadata.labels.course // ""' <<<"$c")" = platform-engineering ] || fail "the CRD must carry the label course=platform-engineering (teardown finds it by name, the course finds it by label)."
[ "$(jq -r '.spec.scope' <<<"$c")" = Cluster ] || fail "TenantNamespace must be cluster-scoped: it describes a namespace, so it cannot live inside one."
[ "$(jq -r '.spec.names.kind' <<<"$c")" = TenantNamespace ] || fail "the kind must be TenantNamespace."
jq -e '.spec.names.shortNames // [] | index("tns")' <<<"$c" >/dev/null || fail "kubectl get tns should work: add the short name tns."
jq -e '[.spec.versions[] | select(.name=="v1alpha1" and .served and .storage)] | length == 1' <<<"$c" >/dev/null \
    || fail "version v1alpha1 must exist, be served, and be the storage version."
# Discovery can lag a fresh CRD by a moment.
wait_for 20 kc get tns >/dev/null || fail "kubectl get tns does not work 20s after the CRD was installed."

# ---------------------------------------------------------------- helpers -----------
obj() { # obj NAME SPEC_JSON -> a TenantNamespace manifest
    printf '{"apiVersion":"l03.course.example.dev/v1alpha1","kind":"TenantNamespace","metadata":{"name":"%s"},"spec":%s}' "$1" "$2"
}
dry() { # dry NAME SPEC_JSON [kubectl flags] -> stdout: the object as stored; rc != 0 if refused
    local n=$1 s=$2; shift 2
    obj "$n" "$s" | kc create --dry-run=server -o json "$@" -f - 2>"$T/err"
}
FAILS=()
accept() { # accept WHAT NAME SPEC [jq check on the stored object]
    local what=$1 n=$2 s=$3 chk=${4:-}
    local out
    if ! out=$(dry "$n" "$s"); then
        FAILS+=("$what: refused, should be accepted: $(tr '\n' ' ' <"$T/err" | cut -c1-200)")
        return
    fi
    if [ -n "$chk" ] && ! jq -e "$chk" <<<"$out" >/dev/null; then
        FAILS+=("$what: accepted, but the stored object fails the check $chk; its spec is $(jq -c '.spec' <<<"$out")")
    fi
}
refuse() { # refuse WHAT NAME SPEC TEXT  (TEXT must appear in the error)
    local what=$1 n=$2 s=$3 text=$4
    if dry "$n" "$s" >/dev/null; then
        FAILS+=("$what: accepted, should be refused")
        return
    fi
    grep -qF -- "$text" "$T/err" || FAILS+=("$what: refused, but the message does not contain \"$text\": $(tr '\n' ' ' <"$T/err" | cut -c1-220)")
}

# ---------------------------------------------------------------- create rules ------
info "creates: required fields, formats, defaults, cross-field rules"
accept "a minimal tenant gets the defaults" m13-l03-min '{"team":"payments"}' \
    '.spec.tier == "bronze" and .spec.quota.cpu == "2" and .spec.quota.memory == "4Gi"'
accept "a partial quota keeps the other default" m13-l03-part '{"team":"payments","quota":{"memory":"8Gi"}}' \
    '.spec.quota.cpu == "2" and .spec.quota.memory == "8Gi"'
refuse "no spec.team" m13-l03-noteam '{"tier":"silver"}' "spec.team"
refuse "spec.team with capitals and an underscore" m13-l03-caps '{"team":"Payments_Team"}' "spec.team"
refuse "spec.team ending in a hyphen" m13-l03-hyphen '{"team":"payments-"}' "spec.team"
refuse "spec.team of 31 characters" m13-l03-long '{"team":"abcdefghijklmnopqrstuvwxyz01234"}' "spec.team"
accept "spec.team of 30 characters" m13-l03-thirty '{"team":"abcdefghijklmnopqrstuvwxyz0123"}'
refuse "tier platinum" m13-l03-plat '{"team":"payments","tier":"platinum"}' "spec.tier"
refuse "bronze with 8 CPUs" m13-l03-b8 '{"team":"payments","quota":{"cpu":"8"}}' "bronze tenants are limited to 4 CPUs"
refuse "bronze with 4500m CPUs" m13-l03-b45 '{"team":"payments","tier":"bronze","quota":{"cpu":"4500m"}}' "bronze tenants are limited to 4 CPUs"
accept "bronze with 3500m CPUs" m13-l03-b35 '{"team":"payments","quota":{"cpu":"3500m"}}'
accept "gold with 8 CPUs" m13-l03-g8 '{"team":"payments","tier":"gold","quota":{"cpu":"8"}}'
refuse "quota.cpu that is not a quantity" m13-l03-lots '{"team":"payments","tier":"gold","quota":{"cpu":"lots"}}' "quota.cpu"
refuse "quota.memory that is not a quantity" m13-l03-gb '{"team":"payments","quota":{"memory":"4GB"}}' "quota.memory"
refuse "a registry listed twice" m13-l03-dup '{"team":"payments","allowedRegistries":["registry.example.com","registry.example.com"]}' "allowedRegistries"
refuse "six registries" m13-l03-six '{"team":"payments","allowedRegistries":["a.example.com","b.example.com","c.example.com","d.example.com","e.example.com","f.example.com"]}' "allowedRegistries"
accept "five registries" m13-l03-five '{"team":"payments","allowedRegistries":["a.example.com","b.example.com","c.example.com","d.example.com","e.example.com"]}'
refuse "a name outside m13-l03-" acme '{"team":"payments"}' "name must start with m13-l03-"
# Unknown fields: kubectl's default (strict) field validation would refuse them outright;
# with --validate=false the server takes the object and prunes what the schema doesn't
# declare.
if ! out=$(dry m13-l03-prune '{"team":"payments","colour":"blue"}' --validate=false); then
    FAILS+=("an object with an unknown field spec.colour, sent with --validate=false, was refused: $(tr '\n' ' ' <"$T/err" | cut -c1-200)")
elif jq -e '.spec | has("colour")' <<<"$out" >/dev/null; then
    FAILS+=("an unknown field spec.colour was stored. A structural schema without x-kubernetes-preserve-unknown-fields prunes it.")
fi

# ---------------------------------------------------------------- a real object -----
info "a stored object: status subresource, immutability, transition rules, columns"
kc delete "$RES" m13-l03-acme --ignore-not-found --wait=true >/dev/null 2>&1
printf '{"apiVersion":"l03.course.example.dev/v1alpha1","kind":"TenantNamespace","metadata":{"name":"m13-l03-acme"},"spec":{"team":"acme"},"status":{"namespace":"forged","conditions":[{"type":"Ready","status":"True"}]}}' \
    | kc create -f - >/dev/null 2>"$T/err" || fail "creating m13-l03-acme with a status block was refused: $(head -c 200 "$T/err")"
got=$(kc get "$RES" m13-l03-acme -o json)
jq -e '(.status // {}) | has("namespace") | not' <<<"$got" >/dev/null \
    || FAILS+=("status sent on create was stored. With the status subresource enabled, the main endpoint ignores status, so a user cannot forge it.")
[ "$(jq -r '.metadata.generation' <<<"$got")" = 1 ] || FAILS+=("a new object should have metadata.generation 1.")

if kc patch "$RES" m13-l03-acme --type merge -p '{"spec":{"team":"other"}}' >/dev/null 2>"$T/err"; then
    FAILS+=("changing spec.team was accepted; it must be immutable.")
else
    grep -qF "team is immutable" "$T/err" || FAILS+=("changing spec.team was refused without the message \"team is immutable\": $(head -c 200 "$T/err")")
fi
kc patch "$RES" m13-l03-acme --type merge -p '{"spec":{"tier":"gold","quota":{"cpu":"8"}}}' >/dev/null 2>"$T/err" \
    || FAILS+=("upgrading bronze to gold with 8 CPUs was refused: $(head -c 200 "$T/err")")
[ "$(kc get "$RES" m13-l03-acme -o jsonpath='{.metadata.generation}')" = 2 ] \
    || FAILS+=("a spec change should bump metadata.generation to 2.")
if kc patch "$RES" m13-l03-acme --type merge -p '{"spec":{"tier":"bronze","quota":{"cpu":"1"}}}' >/dev/null 2>"$T/err"; then
    FAILS+=("gold straight to bronze was accepted.")
else
    grep -qF "a gold tenant cannot drop straight to bronze" "$T/err" \
        || FAILS+=("gold to bronze was refused without the message \"a gold tenant cannot drop straight to bronze\": $(head -c 200 "$T/err")")
fi
kc patch "$RES" m13-l03-acme --type merge -p '{"spec":{"tier":"silver"}}' >/dev/null 2>"$T/err" \
    || FAILS+=("gold to silver was refused: $(head -c 200 "$T/err")")
accept "bronze straight to gold is only limited on updates, not on creates" m13-l03-newbronze '{"team":"acme","tier":"bronze"}'

kc patch "$RES" m13-l03-acme --subresource=status --type merge \
    -p '{"status":{"namespace":"m13-l03-acme","observedGeneration":3,"conditions":[{"type":"Ready","status":"True","reason":"Reconciled","message":"ok","observedGeneration":3,"lastTransitionTime":"2026-01-01T00:00:00Z"}]}}' \
    >/dev/null 2>"$T/err" || FAILS+=("a controller-style write to the status subresource was refused: $(head -c 200 "$T/err")")
got=$(kc get "$RES" m13-l03-acme -o json)
[ "$(jq -r '.status.namespace // ""' <<<"$got")" = m13-l03-acme ] || FAILS+=("status.namespace written through /status was not stored (is status in the schema?).")
[ "$(jq -r '.metadata.generation' <<<"$got")" = 3 ] || FAILS+=("a status write must not bump metadata.generation (it should still be 3 after two spec changes).")

# Printer columns, as the server renders them.
kc get tns m13-l03-acme >"$T/cols" 2>&1 || FAILS+=("kubectl get tns m13-l03-acme failed: $(head -c 200 "$T/cols")")
hdr=$(head -1 "$T/cols" | tr -s ' ')
row=$(sed -n 2p "$T/cols" | tr -s ' ')
[ "$hdr" = "NAME TEAM TIER READY AGE" ] || FAILS+=("kubectl get tns should show the columns NAME TEAM TIER READY AGE, in that order; it shows: $hdr")
case "$row" in
    "m13-l03-acme acme silver True "*) ;;
    *) FAILS+=("the row for m13-l03-acme should read 'm13-l03-acme acme silver True <age>'; it reads: $row") ;;
esac

# ---------------------------------------------------------------- verdict -----------
kc delete "$RES" m13-l03-acme --ignore-not-found --wait=false >/dev/null 2>&1
clean=()
for f in "${FAILS[@]}"; do [ -n "$f" ] && clean+=("$f"); done
if [ ${#clean[@]} -gt 0 ]; then
    for f in "${clean[@]}"; do echo "  - $f" >&2; done
    fail "${#clean[@]} case(s) above do not behave as the contract says."
fi
pass "TenantNamespace validates, defaults, prunes, protects its status and immutable fields, and prints its columns."
