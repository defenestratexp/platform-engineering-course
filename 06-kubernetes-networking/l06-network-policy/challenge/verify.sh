#!/usr/bin/env bash
# m06-l06 verify: runs a connectivity matrix from inside every pod. Each allowed
# flow must connect; each denied flow must fail (the prober gives up after 3s). Name
# resolution must keep working from every tier. The grade is the live behaviour, not
# the shape of your YAML.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=m06-l06
MON=m06-l06-mon
S=svc.cluster.local

for ns in $NS $MON; do
    kc get namespace "$ns" >/dev/null 2>&1 || unrunnable "namespace $ns does not exist. Run ./setup.sh first."
done
for d in web api db; do assert_k8s_ready $NS $d 1 "Run ./teardown.sh && ./setup.sh if you deleted it."; done
for d in prometheus canary; do assert_k8s_ready $MON $d 1 "Run ./teardown.sh && ./setup.sh if you deleted it."; done

n=$(kc -n $MON get networkpolicy --no-headers 2>/dev/null | wc -l)
[ "$n" -eq 0 ] || fail "namespace $MON has NetworkPolicies. That namespace belongs to the monitoring team; all of your policies go in $NS."

WEB=web.$NS.$S API=api.$NS.$S DB=db.$NS.$S CANARY=canary.$MON.$S
errors=()

# check <ns> <deploy> <allow|deny> <target>...
check() {
    local ns=$1 src=$2 want=$3; shift 3
    local out line target
    out=$(kc -n "$ns" exec "deploy/$src" -- python3 /kit/kit.py probe "$@" 2>&1) \
        || { errors+=("could not run the prober in $ns/$src: $(head -1 <<<"$out")"); return; }
    for target in "$@"; do
        line=$(awk -v t="$target" '$2 == t' <<<"$out" | head -1)
        case "$want:${line%% *}" in
            allow:OK|deny:FAIL) info "ok   $src -> $target ($want)" ;;
            allow:*) errors+=("$src -> $target should be ALLOWED but failed (${line#FAIL $target })") ;;
            deny:*)  errors+=("$src -> $target should be DENIED but connected") ;;
        esac
    done
}

info "allowed flows and DNS"
check $NS  web        allow "$API:8080" "dns:$DB" "dns:api" "dns:kubernetes.default.$S"
check $NS  api        allow "$DB:5432"  "dns:$WEB" "dns:db"
check $NS  db         allow "dns:$API" "dns:web"
check $MON prometheus allow "$WEB:9090" "$API:9090" "$DB:9090"

info "denied flows"
check $NS  web        deny "$API:9090" "$DB:5432" "$DB:9090" "$CANARY:7000"
check $NS  api        deny "$WEB:8080" "$WEB:9090" "$DB:9090" "$CANARY:7000"
check $NS  db         deny "$API:8080" "$WEB:8080" "$API:9090" "$CANARY:7000"
check $MON prometheus deny "$WEB:8080" "$API:8080" "$DB:5432"
check $MON canary     deny "$WEB:9090" "$API:8080" "$DB:9090"

if [ ${#errors[@]} -gt 0 ]; then
    for e in "${errors[@]}"; do printf '  - %s\n' "$e" >&2; done
    fail "${#errors[@]} flow(s) in the matrix are wrong."
fi
pass "every allowed flow connects, every other flow is denied, and DNS works from every tier"
