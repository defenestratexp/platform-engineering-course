#!/usr/bin/env bash
# l02 setup: makes sure the shared course-argo cluster is up (k3s + Argo CD + git
# server; created on first use), creates the git repository m10-l02 from starter/,
# clones it to work/, creates the namespaces the platform team owns, and applies
# the AppProject and the four Applications from the repository.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-argo/common.sh"
WORK="$DRILL_DIR/work"
if [ -e "$WORK" ]; then
    echo "work/ already exists; run ./teardown.sh --keep-cluster first for a clean start." >&2
    exit 1
fi
argo_up
for ns in m10-l02-web m10-l02-api m10-l02-worker m10-l02-reports; do
    if [ "$(kc get namespace "$ns" -o jsonpath='{.status.phase}' 2>/dev/null)" = "Terminating" ]; then
        kc wait --for=delete "namespace/$ns" --timeout=180s >/dev/null 2>&1 || unrunnable "namespace $ns is stuck terminating."
    fi
done
kc -n argocd get application m10-l02-web >/dev/null 2>&1 && { echo "the m10-l02 Applications already exist; run ./teardown.sh --keep-cluster first." >&2; exit 1; }

argo_repo_init m10-l02 "$DRILL_DIR/starter" "$WORK"
# Namespaces the platform team creates for the storefront team.
for ns in m10-l02-web m10-l02-api m10-l02-reports; do
    kc create namespace "$ns" >/dev/null
    kc label namespace "$ns" course=platform-engineering >/dev/null
done
kc apply -f "$WORK/argocd/project.yaml" >/dev/null 2>&1 || unrunnable "could not apply argocd/project.yaml."
kc apply -f "$WORK/argocd/applications.yaml" >/dev/null 2>&1 || unrunnable "could not apply argocd/applications.yaml."
echo
echo "Ready. Your clone of the config repository is work/ (origin = the repo Argo CD reads)."
echo "Watch: kubectl --context k3d-course-argo -n argocd get applications -w"
