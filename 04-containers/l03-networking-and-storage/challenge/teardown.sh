#!/usr/bin/env bash
# l03 teardown: removes every course-m04-l03-* container, image, volume and network.
# Leaves work/ alone (including whatever is in work/exports).
set -uo pipefail
P=course-m04-l03
ids=$(docker ps -aq --filter "name=^$P-")
[ -n "$ids" ] && docker rm -f -v $ids >/dev/null
vols=$(docker volume ls -q --filter "name=^$P-")
[ -n "$vols" ] && docker volume rm $vols >/dev/null
nets=$(docker network ls -q --filter "name=^$P-")
[ -n "$nets" ] && docker network rm $nets >/dev/null
imgs=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$P-" || true)
[ -n "$imgs" ] && docker image rm -f $imgs >/dev/null
echo "l03 torn down (containers, volumes, networks and images named $P-*)."
