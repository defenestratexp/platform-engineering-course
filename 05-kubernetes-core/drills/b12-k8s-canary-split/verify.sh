#!/usr/bin/env bash
# Objective pass/fail for b12-k8s-canary-split. No self-grading.
#
# Asserts the SYMPTOM is gone, through the Service clients actually use:
#   - web-stable still has 4 Ready pods and web-canary at least 1;
#   - the `web` Service's ready endpoints are all v1 or v2, with at least 4 v1 and
#     at least 1 v2, and v2 is at most a quarter of them (kube-proxy spreads
#     connections evenly across ready endpoints, so this IS the traffic split);
#   - sampled requests to http://web/ from inside the namespace get both versions.
# Any viable fix passes; the check never looks at how the YAML was changed.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b12
assert_k8s_ready $NS web-stable 4 "Stable has to keep serving at full size."
assert_k8s_ready $NS web-canary 1 "The canary has to actually run."
assert_k8s_ready $NS loadgen 1 "Run ./setup.sh if the environment is gone."

ready_ips() {
    kc -n $NS get endpointslices -l kubernetes.io/service-name=web \
        -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' 2>/dev/null \
        | grep . | sort -u
}
version_of() {
    kc -n $NS exec deploy/loadgen -- curl -s --max-time 3 "http://$1/" 2>/dev/null | awk '{print $1}'
}

split_ok() {
    local ip v v1=0 v2=0 other=0
    for ip in $(ready_ips); do
        v=$(version_of "$ip")
        case "$v" in v1) v1=$((v1+1)) ;; v2) v2=$((v2+1)) ;; *) other=$((other+1)) ;; esac
    done
    SPLIT="v1=$v1 v2=$v2 other=$other"
    [ "$other" -eq 0 ] && [ "$v1" -ge 4 ] && [ "$v2" -ge 1 ] && [ $((v2 * 4)) -le $((v1 + v2)) ]
}
SPLIT="none"
wait_for 45 split_ok || fail "the web Service's ready endpoints are not a valid canary split (ready endpoints by version: $SPLIT). Want at least 4 v1, at least 1 v2, v2 at most a quarter, nothing else."
info "web endpoints by version: $SPLIT"

sample() {
    kc -n $NS exec deploy/loadgen -- sh -c \
        'i=0; while [ $i -lt 80 ]; do curl -s --max-time 2 http://web/ | cut -d" " -f1; i=$((i+1)); done' 2>/dev/null \
        | sort | uniq -c | tr '\n' ' '
}
SEEN=$(sample)
info "80 requests to http://web/: $SEEN"
echo "$SEEN" | grep -q ' v1' || fail "no v1 answers through http://web/: stable is not serving."
echo "$SEEN" | grep -q ' v2' || fail "no v2 answers through http://web/ in 80 requests: the canary still gets no traffic."
pass "the web Service splits traffic between stable v1 and a minority canary v2 ($SPLIT)."
