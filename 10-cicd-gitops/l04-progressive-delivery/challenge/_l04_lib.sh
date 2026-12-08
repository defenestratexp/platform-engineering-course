# Shared by setup.sh, verify.sh and teardown.sh for l04.
L04_IMAGE=course.local/m10-l04/checkout
L04_APP=m10-l04-checkout
L04_NS=m10-l04
L04_BAD=1.1.0
L04_GOOD="1.2.0 1.3.0 1.0.0"

l04_versions() { grep -v '^#' "$DRILL_DIR/images/versions.txt" | awk 'NF==2'; }

# Build one image per version from images/ and load them into the cluster
# (k3d image import), so pods start them without any registry.
l04_build_images() {
    local v rate imgs=()
    while read -r v rate; do
        docker build -q -t "$L04_IMAGE:$v" --build-arg "VERSION=$v" --build-arg "ERROR_RATE=$rate" "$DRILL_DIR/images" >/dev/null \
            || unrunnable "docker build of $L04_IMAGE:$v failed."
        imgs+=("$L04_IMAGE:$v")
    done < <(l04_versions)
    k3d image import -c "$ARGO_CLUSTER" "${imgs[@]}" >/dev/null 2>&1 \
        || unrunnable "k3d image import into $ARGO_CLUSTER failed."
}

l04_remove_images() {
    local v rate
    while read -r v rate; do docker image rm "$L04_IMAGE:$v" >/dev/null 2>&1 || true; done < <(l04_versions)
}
