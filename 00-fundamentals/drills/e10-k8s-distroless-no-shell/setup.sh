#!/usr/bin/env bash
# Builds the broken environment for e10-k8s-distroless-no-shell. Idempotent: resets to the
# broken state. Builds a small distroless image locally, imports it into the k3d practice
# cluster, and deploys into namespace drill-e10.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_docker
require_cmd k3d
NS=drill-e10; IMG=course-drill/e10-pricing:1.0
docker build -q -t $IMG "$DRILL_DIR/image" >/dev/null
k3d image import $IMG -c practice >/dev/null 2>&1 || unrunnable "could not import $IMG into the practice cluster."
kc delete namespace $NS --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/00-namespace.yaml" >/dev/null
kc apply -f "$DRILL_DIR/manifests/" >/dev/null
running() { kc -n $NS get pods -l app.kubernetes.io/name=pricing -o jsonpath='{.items[0].status.phase}' 2>/dev/null | grep -q Running; }
wait_for 120 running || unrunnable "the pricing pod never started."
sleep 10
echo
echo "Environment up in namespace $NS. The report is in README.md."
kc -n $NS get deploy,pods,svc 2>/dev/null | sed 's/^/    /'
