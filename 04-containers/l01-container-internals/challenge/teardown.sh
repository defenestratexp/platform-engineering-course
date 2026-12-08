#!/usr/bin/env bash
# l01 teardown: removes every course-m04-l01-* container and image. Leaves work/ alone.
set -uo pipefail
P=course-m04-l01
ids=$(docker ps -aq --filter "name=^$P-")
[ -n "$ids" ] && docker rm -f $ids >/dev/null
imgs=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$P-" || true)
[ -n "$imgs" ] && docker image rm -f $imgs >/dev/null
echo "l01 torn down (containers and images named $P-*)."
