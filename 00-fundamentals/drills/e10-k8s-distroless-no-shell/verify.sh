#!/usr/bin/env bash
# Objective pass/fail for e10-k8s-distroless-no-shell. No self-grading.
#
# Asserts the SYMPTOM is gone: the pricing Service answers from inside the cluster with
# prices in the configured currency and region (EUR, eu-west-1). Pointing the Service at
# whatever port the pod happens to listen on is not enough: a pod that never read its
# config answers in USD from region "default".
# Also asserts the image is still the distroless one (no swapping in a shell image), and
# that MY-NOTES.md shows how you looked inside a container with no shell.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
NS=drill-e10
kc -n $NS get deploy pricing >/dev/null 2>&1 || unrunnable "deployment $NS/pricing is gone - run ./setup.sh."
img=$(kc -n $NS get deploy pricing -o jsonpath='{.spec.template.spec.containers[0].image}')
[ "$img" = course-drill/e10-pricing:1.0 ] || fail "pricing now runs $img. Fix the deployment, not the image."
kc -n $NS rollout status deploy/pricing --timeout=90s >/dev/null 2>&1 || fail "the pricing rollout is not complete: no Ready pod."

out=$(kc -n $NS run "verify-$RANDOM" --rm -i --quiet --restart=Never --image=busybox:1.36 \
      --command -- wget -qO- -T 5 "http://pricing/price?sku=A1" 2>/dev/null)
info "pricing answered: ${out:-<nothing>}"
[ -n "$out" ] || fail "the pricing Service did not answer from inside the cluster."
printf '%s' "$out" | grep -q '"currency": "EUR"' || fail "pricing answers, but not in EUR: it is not running with its configuration."
printf '%s' "$out" | grep -q '"region": "eu-west-1"' || fail "pricing answers, but not for region eu-west-1."

N="$DRILL_DIR/MY-NOTES.md"
grep -Eqi 'kubectl debug|nsenter|crictl' "$N" || fail "MY-NOTES.md does not show how you got inside a container that has no shell."
pass "pricing serves EUR prices for eu-west-1 from its distroless image."
