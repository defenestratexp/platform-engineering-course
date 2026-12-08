#!/usr/bin/env bash
# deploy.sh <environment> <image-reference>
# Points the shop-api Deployment in <environment> at <image-reference> and waits
# for the rollout. (In this exercise nothing runs it; it shows the contract.)
set -euo pipefail
env=$1 image=$2
kubectl -n shop-api set image deployment/shop-api "api=$image"
kubectl -n shop-api rollout status deployment/shop-api --timeout=10m
echo "deployed $image to $env"
