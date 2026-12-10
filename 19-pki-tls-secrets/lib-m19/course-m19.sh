#!/usr/bin/env bash
# Manage the k3d cluster `course-m19` used by module 19 l04 and l05 (and their "Try it").
#
#   ./course-m19.sh up       create (or start) it and install cert-manager and External Secrets
#   ./course-m19.sh status   what's there
#   ./course-m19.sh down     delete the cluster (whatever is on it)
#
# The challenges' setup.sh scripts run the parts they need; their teardown.sh deletes the
# cluster when no lesson namespace is left on it. Your current kubectl context is never
# changed: use `kubectl --context k3d-course-m19 ...`.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/cluster.sh"
. "$HERE/../../lib/drill.sh"

case "${1:-}" in
    up) m19_up; m19_cert_manager; m19_eso
        echo "Cluster $M19_CLUSTER is ready (context $DRILL_KUBE_CONTEXT): cert-manager $CERT_MANAGER_VERSION, External Secrets chart $ESO_CHART_VERSION." ;;
    down) FORCE=1 m19_down_if_unused ;;
    status)
        if ! m19_exists; then echo "cluster $M19_CLUSTER: not created"; exit 0; fi
        echo "cluster $M19_CLUSTER: $(m19_reachable && echo reachable || echo 'not reachable (stopped?)')"
        if m19_reachable; then
            echo "cert-manager: $(kc -n cert-manager get deploy cert-manager -o jsonpath='{.metadata.annotations.course/version}' 2>/dev/null || echo 'not installed')"
            echo "External Secrets: $(kc -n external-secrets get deploy external-secrets -o jsonpath='{.metadata.annotations.course/version}' 2>/dev/null || echo 'not installed')"
            echo "lesson namespaces: $(kc get ns -o name 2>/dev/null | sed 's#namespace/##' | grep '^m19-' | tr '\n' ' ')"
        fi ;;
    *) echo "usage: $0 up|status|down" >&2; exit 2 ;;
esac
