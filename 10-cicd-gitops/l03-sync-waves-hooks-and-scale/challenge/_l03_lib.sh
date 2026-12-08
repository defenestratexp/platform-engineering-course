# Shared by verify.sh and teardown.sh for l03: remove everything the bootstrap
# made, so the next bootstrap starts from an empty cluster.
l03_wipe() {
    local deadline
    kc -n argocd delete application m10-l03-root --ignore-not-found --wait=false >/dev/null 2>&1 || true
    deadline=$(( SECONDS + 240 ))
    while [ $SECONDS -lt $deadline ]; do
        [ -z "$(kc -n argocd get applications,applicationsets -o name 2>/dev/null | grep '/m10-l03-')" ] && break
        sleep 3
    done
    # Anything left (an Application without the resources finalizer, a stuck one):
    # strip finalizers and delete, then clean up what it deployed ourselves.
    local o
    for o in $(kc -n argocd get applications,applicationsets -o name 2>/dev/null | grep '/m10-l03-'); do
        kc -n argocd patch "$o" --type merge -p '{"metadata":{"finalizers":null}}' >/dev/null 2>&1 || true
        kc -n argocd delete "$o" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    done
    local nss; nss=$(kc get namespaces -o name 2>/dev/null | grep '^namespace/m10-l03-' || true)
    [ -n "$nss" ] && kc delete $nss --ignore-not-found --wait=true --timeout=180s >/dev/null 2>&1 || true
    kc delete crd featureflags.course.example.com --ignore-not-found --timeout=60s >/dev/null 2>&1 || true
}
