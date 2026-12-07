#!/usr/bin/env bash
# l01 teardown: removes the lab containers and network. The netshoot image is kept;
# remove it with `docker image rm nicolaka/netshoot:v0.14` if you no longer want it.
set -uo pipefail
docker rm -f m06-l01-node m06-l01-internet >/dev/null 2>&1
docker network rm m06-l01 >/dev/null 2>&1
echo "l01 lab removed."
