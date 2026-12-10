# Shared helpers for the module 19 challenges that need cluster-wide add-ons (l04
# cert-manager, l05 External Secrets Operator). They run on a dedicated k3d cluster,
# `course-m19`, so nothing cluster-wide lands on `practice`. Source it BEFORE lib/drill.sh
# sets its default context, and before pem.sh:
#
#     DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
#     . "$DRILL_DIR/../../lib-m19/cluster.sh"     # sets DRILL_KUBE_CONTEXT=k3d-course-m19
#     . "$DRILL_DIR/../../../lib/drill.sh"
#
# Provides:
#   m19_up                create (or start) the cluster: API on 127.0.0.1:19440, Traefik on
#                         127.0.0.1:19443 (nothing listens on other interfaces)
#   m19_require           for verify.sh: exit 2 if the cluster is not reachable
#   m19_cert_manager      install the pinned cert-manager (once)
#   m19_eso               install the pinned External Secrets Operator (once)
#   m19_down_if_unused    delete the cluster when no lesson namespace (m19-*) is left on it
#
# Every download is pinned by version and SHA-256 and cached in lib-m19/.cache/.
# Your current kubectl context is never changed: use --context k3d-course-m19.

M19_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
M19_CLUSTER=course-m19
DRILL_KUBE_CONTEXT=k3d-$M19_CLUSTER
M19_K3S_IMAGE=rancher/k3s:v1.35.5-k3s1
M19_HTTPS_PORT=19443
M19_API_PORT=19440        # the API server, published on 127.0.0.1 only
M19_MIN_FREE_MB=${M19_MIN_FREE_MB:-2000}
M19_CACHE="$M19_LIB_DIR/.cache"

CERT_MANAGER_VERSION=v1.21.3
CERT_MANAGER_SHA256=c04a51295adda2b1a775146751f973e787190778c7f35180861d9678876e5c74
ESO_CHART_VERSION=2.15.0
ESO_CHART_SHA256=ed94d41cc67e392ea45e370345eb491b0fdc21387f1aaaefcf8e2e6c85089e1d

m19_exists() { k3d cluster list "$M19_CLUSTER" >/dev/null 2>&1; }
m19_reachable() { kubectl --context "$DRILL_KUBE_CONTEXT" get --raw /readyz >/dev/null 2>&1; }

m19_require() {
    require_cmd kubectl
    m19_reachable || unrunnable "the cluster '$M19_CLUSTER' (context $DRILL_KUBE_CONTEXT) is not reachable. Run ./setup.sh, or: k3d cluster start $M19_CLUSTER"
}

# _m19_fetch <url> <sha256> <file name>: download once into the cache, checked.
_m19_fetch() {
    local url=$1 want=$2 name=$3 got tmp
    mkdir -p "$M19_CACHE"
    if [ -s "$M19_CACHE/$name" ]; then
        got=$( (sha256sum "$M19_CACHE/$name" 2>/dev/null || shasum -a 256 "$M19_CACHE/$name") | cut -d' ' -f1)
        [ "$got" = "$want" ] && { echo "$M19_CACHE/$name"; return 0; }
    fi
    tmp=$(mktemp)
    curl -fsSL --retry 2 --connect-timeout 10 -o "$tmp" "$url" || { rm -f "$tmp"; unrunnable "could not download $url (offline?)."; }
    got=$( (sha256sum "$tmp" 2>/dev/null || shasum -a 256 "$tmp") | cut -d' ' -f1)
    if [ "$got" != "$want" ]; then rm -f "$tmp"; unrunnable "checksum mismatch for $name (got $got). Not using it."; fi
    mv "$tmp" "$M19_CACHE/$name"
    echo "$M19_CACHE/$name"
}

m19_up() {
    require_docker
    require_cmd k3d "Install it from https://k3d.io"
    require_cmd kubectl
    require_cmd curl
    if m19_exists; then
        m19_reachable || { echo "Starting the existing $M19_CLUSTER cluster..."; k3d cluster start "$M19_CLUSTER" >/dev/null; }
    else
        local free
        free=$(awk '/^MemAvailable:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)
        if [ "${free:-0}" -gt 0 ] && [ "$free" -lt "$M19_MIN_FREE_MB" ]; then
            unrunnable "only ${free} MiB of memory is available; the $M19_CLUSTER cluster needs about ${M19_MIN_FREE_MB} MiB."
        fi
        local p
        for p in "$M19_HTTPS_PORT" "$M19_API_PORT"; do
            if (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then
                unrunnable "127.0.0.1:$p is in use; the $M19_CLUSTER cluster needs it (API on $M19_API_PORT, ingress on $M19_HTTPS_PORT)."
            fi
        done
        echo "Creating k3d cluster $M19_CLUSTER (1 server; API on 127.0.0.1:$M19_API_PORT, ingress on 127.0.0.1:$M19_HTTPS_PORT; your kubectl context is left alone)..."
        k3d cluster create "$M19_CLUSTER" \
            --image "$M19_K3S_IMAGE" \
            --servers 1 --agents 0 \
            --api-port "127.0.0.1:$M19_API_PORT" \
            --port "127.0.0.1:$M19_HTTPS_PORT:443@loadbalancer" \
            --kubeconfig-update-default --kubeconfig-switch-context=false \
            --wait >/dev/null || unrunnable "k3d could not create the $M19_CLUSTER cluster."
    fi
    wait_for 120 m19_reachable || unrunnable "the $M19_CLUSTER API server did not come up."
    wait_for 180 kc -n kube-system rollout status deploy/coredns --timeout=5s \
        || unrunnable "CoreDNS on $M19_CLUSTER did not become ready."
    kc label namespace default course=platform-engineering --overwrite >/dev/null 2>&1 || true
}

m19_cert_manager() {
    local have file d
    have=$(kc -n cert-manager get deploy cert-manager -o jsonpath='{.metadata.annotations.course/version}' 2>/dev/null || true)
    if [ "$have" != "$CERT_MANAGER_VERSION" ]; then
        file=$(_m19_fetch "https://github.com/cert-manager/cert-manager/releases/download/$CERT_MANAGER_VERSION/cert-manager.yaml" \
            "$CERT_MANAGER_SHA256" "cert-manager-$CERT_MANAGER_VERSION.yaml") || exit 2
        echo "Installing cert-manager $CERT_MANAGER_VERSION..."
        kc apply --server-side --force-conflicts -f "$file" >/dev/null \
            || unrunnable "applying the cert-manager manifest failed."
        kc -n cert-manager annotate deploy cert-manager "course/version=$CERT_MANAGER_VERSION" --overwrite >/dev/null
    fi
    for d in cert-manager cert-manager-cainjector cert-manager-webhook; do
        kc -n cert-manager rollout status "deploy/$d" --timeout=300s >/dev/null \
            || unrunnable "cert-manager component $d did not become ready (kubectl --context $DRILL_KUBE_CONTEXT -n cert-manager get pods)."
    done
    # the webhook answers only once its own certificate is injected; probe with a dry run
    wait_for 120 _m19_cm_webhook_ok || unrunnable "the cert-manager webhook is not answering."
}
_m19_cm_webhook_ok() {
    kc apply --dry-run=server -f - >/dev/null 2>&1 <<'YAML'
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: m19-webhook-probe
spec:
  selfSigned: {}
YAML
}

m19_eso() {
    local have chart
    require_cmd helm "Install Helm 3 from https://helm.sh"
    have=$(kc -n external-secrets get deploy external-secrets -o jsonpath='{.metadata.annotations.course/version}' 2>/dev/null || true)
    if [ "$have" != "$ESO_CHART_VERSION" ]; then
        chart=$(_m19_fetch "https://github.com/external-secrets/external-secrets/releases/download/helm-chart-$ESO_CHART_VERSION/external-secrets-$ESO_CHART_VERSION.tgz" \
            "$ESO_CHART_SHA256" "external-secrets-$ESO_CHART_VERSION.tgz") || exit 2
        echo "Installing External Secrets Operator (chart $ESO_CHART_VERSION)..."
        helm --kube-context "$DRILL_KUBE_CONTEXT" upgrade --install external-secrets "$chart" \
            -n external-secrets --create-namespace --wait --timeout 6m >/dev/null \
            || unrunnable "installing External Secrets Operator failed (helm)."
        kc -n external-secrets annotate deploy external-secrets "course/version=$ESO_CHART_VERSION" --overwrite >/dev/null
    fi
    local d
    for d in external-secrets external-secrets-webhook external-secrets-cert-controller; do
        kc -n external-secrets rollout status "deploy/$d" --timeout=300s >/dev/null \
            || unrunnable "External Secrets component $d did not become ready."
    done
}

# Delete the cluster when no lesson namespace is left on it (or always, with FORCE=1).
m19_down_if_unused() {
    m19_exists || return 0
    local left=""
    if m19_reachable; then
        left=$(kc get ns -o name 2>/dev/null | sed 's#namespace/##' | grep '^m19-' | tr '\n' ' ')
    fi
    if [ -n "$left" ] && [ -z "${FORCE:-}" ]; then
        echo "Keeping cluster $M19_CLUSTER: other lessons still use it ($left). FORCE=1 to delete anyway."
        return 0
    fi
    echo "Deleting k3d cluster $M19_CLUSTER..."
    k3d cluster delete "$M19_CLUSTER" >/dev/null 2>&1 || true
}
