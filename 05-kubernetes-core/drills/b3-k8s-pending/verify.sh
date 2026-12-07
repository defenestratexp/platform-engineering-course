#!/usr/bin/env bash
# Objective pass/fail for b3-k8s-pending. No self-grading.
#
# Asserts the SYMPTOM is gone: report-builder has a Ready pod. Any viable fix passes.
# It also asserts the pod still declares a CPU request, because deleting the
# requests altogether "fixes" scheduling by making the pod BestEffort - first to be
# evicted under pressure and invisible to capacity planning. That is a new problem.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_kube
NS=drill-b3
assert_k8s_ready $NS report-builder 1 "The pod is still not scheduled and running."

req=$(kc -n $NS get deploy report-builder -o jsonpath='{.spec.template.spec.containers[0].resources.requests.cpu}' 2>/dev/null)
[ -n "$req" ] || fail "report-builder runs, but it no longer requests any CPU. Size the request; don't delete it."
pass "report-builder is scheduled and Ready, with a CPU request of $req."
