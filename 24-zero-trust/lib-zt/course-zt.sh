#!/usr/bin/env bash
# Manage the k3d cluster `course-zt` used by module 24 l02 and l04 (and their "Try it").
#
#   ./course-zt.sh up       create (or start) it and install SPIRE and Istio
#   ./course-zt.sh status   what's there
#   ./course-zt.sh down     delete the cluster (whatever is on it)
#
# The challenges' setup.sh scripts install only the parts they need; their teardown.sh
# deletes the cluster when no lesson namespace is left on it. Your current kubectl context
# is never changed: use `kubectl --context k3d-course-zt ...`.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/cluster.sh"
. "$HERE/../../lib/drill.sh"

case "${1:-}" in
    up) zt_up; zt_spire; zt_istio
        echo "Cluster $ZT_CLUSTER is ready (context $DRILL_KUBE_CONTEXT): SPIRE $SPIRE_VERSION, Istio $ISTIO_VERSION." ;;
    down) FORCE=1 zt_down_if_unused ;;
    status)
        if ! zt_exists; then echo "cluster $ZT_CLUSTER: not created"; exit 0; fi
        echo "cluster $ZT_CLUSTER: $(zt_reachable && echo reachable || echo 'not reachable (stopped?)')"
        if zt_reachable; then
            echo "SPIRE: $(kc -n spire get statefulset spire-server -o jsonpath='{.metadata.annotations.course/version}' 2>/dev/null || echo 'not installed')"
            echo "Istio: $(kc -n istio-system get deploy istiod -o jsonpath='{.metadata.annotations.course/version}' 2>/dev/null || echo 'not installed')"
            echo "lesson namespaces: $(kc get ns -o name 2>/dev/null | sed 's#namespace/##' | grep '^m24-' | tr '\n' ' ')"
        fi ;;
    *) echo "usage: $0 up|status|down" >&2; exit 2 ;;
esac
