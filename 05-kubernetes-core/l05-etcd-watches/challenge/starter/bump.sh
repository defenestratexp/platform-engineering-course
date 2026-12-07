#!/usr/bin/env bash
# bump.sh <namespace> <configmap>
# Adds one to data.count of the ConfigMap.
#
# Starter version. It works when you run it by itself. Read the challenge README to see
# why that isn't enough, then make it correct.
set -euo pipefail
ns=$1 name=$2
ctx=${DRILL_KUBE_CONTEXT:-k3d-practice}

n=$(kubectl --context "$ctx" -n "$ns" get configmap "$name" -o jsonpath='{.data.count}')
kubectl --context "$ctx" -n "$ns" patch configmap "$name" --type merge \
    -p "{\"data\":{\"count\":\"$((n + 1))\"}}" >/dev/null
