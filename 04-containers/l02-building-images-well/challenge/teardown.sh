#!/usr/bin/env bash
# l02 teardown: removes course-m04-l02-* containers and images. Leaves work/ alone. The
# BuildKit cache is shared with every other build on the machine, so it is left alone.
set -uo pipefail
P=course-m04-l02
ids=$(docker ps -aq --filter "name=^$P-")
[ -n "$ids" ] && docker rm -f $ids >/dev/null
imgs=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep "^$P-" || true)
[ -n "$imgs" ] && docker image rm -f $imgs >/dev/null
echo "l02 torn down (containers and images named $P-*)."
echo "Build cache is shared by every build on this machine; to reclaim it: docker builder prune"
