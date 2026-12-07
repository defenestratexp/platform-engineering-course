#!/usr/bin/env bash
# Promotion pipeline for the app: dev, then stage, then prod.
# First draft. See ../README.md for what it is supposed to do.
set -x
cd "$(dirname "$0")"

cmd=${1:-}
for env in dev stage prod; do
    case $cmd in
        plan)
            terraform -chdir="envs/$env" init -input=false
            terraform -chdir="envs/$env" plan -input=false -var "api_token=$API_TOKEN"
            ;;
        apply)
            terraform -chdir="envs/$env" apply -input=false -auto-approve -var "api_token=$API_TOKEN"
            ;;
        drift)
            terraform -chdir="envs/$env" plan -input=false -var "api_token=$API_TOKEN"
            ;;
    esac
done
