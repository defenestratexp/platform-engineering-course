#!/usr/bin/env bash
# l19-probes-shutdown setup: copies the starter into work/ and rebuilds the lab database
# (course-m14-mysql) in the state this lesson starts from: stage 'users'.
# Also writes a self-signed localhost certificate to work/assets/tls/.
# Creates namespace m14-l19, points Service mysql at the lab database, and
# deploys the starter app there (image built from work/, imported into k3d).
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../../lib-notebin/common.sh"
require_docker
require_kube

nb_copy_starter
"$NB_DB" up users
nb_make_tls "$NB_WORK/assets/tls"
require_cmd k3d

NS=m14-l19
IMAGE=course-m14-notebin:l19-start
kc get namespace "$NS" >/dev/null 2>&1 || kc create namespace "$NS"
"$NB_DB" k3d "$NS"

# The starting state: the app as l18 left it, running in the namespace.
echo "building $IMAGE from work/ ..."
docker build -q -t "$IMAGE" "$NB_WORK" >/dev/null
k3d image import "$IMAGE" -c practice >/dev/null
sed -i -E "s|^( *image: *)course-m14-notebin:.*$|\1$IMAGE|" "$NB_WORK/deploy/deployment.yaml"

# Secrets are created here, never written into work/. The DSN goes through a
# private temp file so it never appears on a command line.
umask 077
printf 'web:%s@tcp(mysql:3306)/notebin?parseTime=true' "$("$NB_DB" password web)" >"$NB_TMP/dsn"
kc -n "$NS" create secret generic notebin-db --from-file=dsn="$NB_TMP/dsn" \
    --dry-run=client -o yaml | kc apply -f - >/dev/null
kc -n "$NS" create secret tls notebin-tls --cert="$NB_WORK/assets/tls/cert.pem" \
    --key="$NB_WORK/assets/tls/key.pem" --dry-run=client -o yaml | kc apply -f - >/dev/null
kc -n "$NS" apply -f "$NB_WORK/deploy/" >/dev/null
kc -n "$NS" rollout status deploy/notebin --timeout=120s

echo
echo "Ready. The app's DSN for this machine:  ../../lib-notebin/db dsn"
echo "Read README.md, then work in work/."
