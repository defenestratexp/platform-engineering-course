#!/usr/bin/env bash
# l04 teardown: removes every course-m04-l04-* container, network and image, and any
# course-m04-l04-* debug containers you named that way. Leaves work/ alone.
set -uo pipefail
P=course-m04-l04
ids=$(docker ps -aq --filter "name=^$P-")
[ -n "$ids" ] && docker rm -f -v $ids >/dev/null
nets=$(docker network ls -q --filter "name=^$P-")
[ -n "$nets" ] && docker network rm $nets >/dev/null
imgs=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$P-" || true)
[ -n "$imgs" ] && docker image rm -f $imgs >/dev/null
echo "l04 torn down (containers, networks and images named $P-*)."
