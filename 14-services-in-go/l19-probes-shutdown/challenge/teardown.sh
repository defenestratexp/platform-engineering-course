#!/usr/bin/env bash
# l19-probes-shutdown teardown: removes the lab database container, namespace m14-l19 and the course-m14-notebin images.
# Your code in work/ is kept: delete work/ yourself to start the lesson over.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"
require_docker
if kc get --raw /readyz >/dev/null 2>&1; then
    kc delete namespace m14-l19 --ignore-not-found --wait=true
fi
"$NB_DB" down
# Images imported with `k3d image import` live in each node's containerd.
for node in $(docker ps --format '{{.Names}}' | grep -E '^k3d-practice-(server|agent)-[0-9]+$'); do
    docker exec "$node" sh -c "crictl images 2>/dev/null | awk '/course-m14-notebin/ {print \$3}' | xargs -r crictl rmi" >/dev/null 2>&1 || true
done
imgs=$(docker images --format '{{.Repository}}:{{.Tag}}' | grep '^course-m14-' || true)
[ -n "$imgs" ] && docker rmi -f $imgs >/dev/null && echo "removed images: $(echo $imgs)"
echo "work/ was left in place."
