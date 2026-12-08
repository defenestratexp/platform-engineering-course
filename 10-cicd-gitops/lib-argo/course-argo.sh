#!/usr/bin/env bash
# Manage the shared k3d cluster `course-argo` used by module 10 l02, l03 and l04.
#
#   ./course-argo.sh up       create (or start) it: k3s, Argo CD, the in-cluster git server
#   ./course-argo.sh status   what's there
#   ./course-argo.sh down     delete the cluster and every lesson's git repository
#
# Each challenge's setup.sh runs `up` for you, and its teardown.sh runs `down`
# unless you pass --keep-cluster. Your current kubectl context is never changed:
# use `kubectl --context k3d-course-argo ...` (or `kubectl config use-context`).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/../../lib/drill.sh"
. "$HERE/common.sh"

case "${1:-}" in
    up) argo_up ;;
    down) argo_down ;;
    status)
        if ! argo_cluster_exists; then echo "cluster $ARGO_CLUSTER: not created"; exit 0; fi
        echo "cluster $ARGO_CLUSTER: $(argo_reachable && echo reachable || echo 'not reachable (stopped?)')"
        if argo_reachable; then
            echo "Argo CD: $(kc -n argocd get cm argocd-cm -o jsonpath='{.metadata.annotations.course/argocd-version}' 2>/dev/null || echo 'not installed')"
            echo "Argo Rollouts: $(kc -n argo-rollouts get deploy argo-rollouts -o jsonpath='{.metadata.annotations.course/rollouts-version}' 2>/dev/null || echo 'not installed')"
            echo "Applications:"; kc -n argocd get applications 2>/dev/null | sed 's/^/  /'
        fi
        echo "git repositories: $(ls "$ARGO_GIT_DIR" 2>/dev/null | tr '\n' ' ')" ;;
    *) echo "usage: $0 up|status|down" >&2; exit 2 ;;
esac
