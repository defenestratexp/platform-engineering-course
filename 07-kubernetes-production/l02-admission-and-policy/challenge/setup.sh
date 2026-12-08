#!/usr/bin/env bash
# l02 setup: a tenant namespace, an exempt system namespace, an unmanaged sandbox
# namespace, the platform's allowed-registries parameter, and the policy work so far
# (copied to work/ and applied).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
kc get --raw /apis/admissionregistration.k8s.io/v1 2>/dev/null | grep -q '"validatingadmissionpolicies"' \
    || unrunnable "this cluster does not serve ValidatingAdmissionPolicy (needs Kubernetes 1.30+)."

for ns in m07-l02-apps m07-l02-system m07-l02-sandbox; do
    if kc get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace $ns already exists; run ./teardown.sh first for a clean start." >&2
        exit 1
    fi
done
if [ -d "$DRILL_DIR/work" ] && [ -z "${KEEP_WORK:-}" ]; then
    echo "work/ already exists. For a fresh start: rm -rf work && ./setup.sh" >&2
    echo "To set up again with your own copy of work/: KEEP_WORK=1 ./setup.sh" >&2
    exit 1
fi

kc create namespace m07-l02-apps
kc label namespace m07-l02-apps course=platform-engineering policy.example.com/enforce=true
kc create namespace m07-l02-system
kc label namespace m07-l02-system course=platform-engineering policy.example.com/enforce=true \
    policy.example.com/exempt=true
kc create namespace m07-l02-sandbox
kc label namespace m07-l02-sandbox course=platform-engineering

# The platform-owned parameter: which registries tenant images may come from.
kc -n m07-l02-system create configmap allowed-registries \
    --from-literal=prefixes='registry.example.com/,mirror.example.com/library/'

kc apply -f "$DRILL_DIR/manifests/canary.yaml" >/dev/null

if [ ! -d "$DRILL_DIR/work" ]; then
    mkdir -p "$DRILL_DIR/work"
    cp "$DRILL_DIR"/starter/*.yaml "$DRILL_DIR/work/"
fi
kc apply -f "$DRILL_DIR/work/"
echo
echo "Namespaces and the policy work so far are in place. Read README.md."
