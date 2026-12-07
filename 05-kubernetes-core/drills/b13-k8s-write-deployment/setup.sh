#!/usr/bin/env bash
# Prepares b13-k8s-write-deployment: an empty namespace. Idempotent: deletes and
# recreates it, so anything you applied is gone. Your manifests/ files are kept.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc delete namespace drill-b13 --ignore-not-found --wait=true >/dev/null
kc apply -f "$DRILL_DIR/manifests/00-namespace.yaml" >/dev/null
echo
echo "Namespace drill-b13 is empty and ready. The spec is in README.md."
echo "Write manifests/api.yaml, then: kubectl -n drill-b13 apply -f manifests/api.yaml"
