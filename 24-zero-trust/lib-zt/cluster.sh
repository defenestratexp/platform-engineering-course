# Shared helpers for the module 24 challenges that install cluster-wide components (l02
# SPIRE, l04 Istio). They run on a throwaway k3d cluster, `course-zt`, so nothing
# cluster-wide lands on `practice`. Source it BEFORE lib/drill.sh sets its default context:
#
#     DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
#     . "$DRILL_DIR/../../lib-zt/cluster.sh"      # sets DRILL_KUBE_CONTEXT=k3d-course-zt
#     . "$DRILL_DIR/../../../lib/drill.sh"
#
# Provides:
#   zt_up               create (or start) the cluster: one server node, API on 127.0.0.1:24440
#                       only, no ingress or load balancer ports
#   zt_require          for verify.sh: exit 2 if the cluster is not reachable
#   zt_spire            install SPIRE server and agent (pinned images) in namespace `spire`
#   zt_istio            install Istio (pinned istioctl, minimal profile, sidecar mode)
#   zt_down_if_unused   delete the cluster when no lesson namespace (m24-*) is left on it
#
# Downloads (istioctl) are pinned by version and SHA-256 and cached in lib-zt/.cache/.
# Your current kubectl context is never changed: use --context k3d-course-zt.

ZT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ZT_CLUSTER=course-zt
DRILL_KUBE_CONTEXT=k3d-$ZT_CLUSTER
ZT_K3S_IMAGE=rancher/k3s:v1.35.5-k3s1
ZT_API_PORT=24440          # the API server, published on 127.0.0.1 only
ZT_MIN_FREE_MB=${ZT_MIN_FREE_MB:-2500}
ZT_CACHE="$ZT_LIB_DIR/.cache"

SPIRE_VERSION=1.17.0
ISTIO_VERSION=1.32.2

zt_exists() { k3d cluster list "$ZT_CLUSTER" >/dev/null 2>&1; }
zt_reachable() { kubectl --context "$DRILL_KUBE_CONTEXT" get --raw /readyz >/dev/null 2>&1; }

zt_require() {
    require_cmd kubectl
    zt_reachable || unrunnable "the cluster '$ZT_CLUSTER' (context $DRILL_KUBE_CONTEXT) is not reachable. Run ./setup.sh, or: k3d cluster start $ZT_CLUSTER"
}

_zt_sha256() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }

# _zt_fetch <url> <sha256> <file name>: download once into the cache, checked.
_zt_fetch() {
    local url=$1 want=$2 name=$3 tmp
    mkdir -p "$ZT_CACHE"
    if [ -s "$ZT_CACHE/$name" ] && [ "$(_zt_sha256 "$ZT_CACHE/$name")" = "$want" ]; then
        echo "$ZT_CACHE/$name"; return 0
    fi
    tmp=$(mktemp)
    curl -fsSL --retry 2 --connect-timeout 10 -o "$tmp" "$url" || { rm -f "$tmp"; unrunnable "could not download $url (offline?)."; }
    if [ "$(_zt_sha256 "$tmp")" != "$want" ]; then rm -f "$tmp"; unrunnable "checksum mismatch for $name. Not using it."; fi
    mv "$tmp" "$ZT_CACHE/$name"
    echo "$ZT_CACHE/$name"
}

zt_up() {
    require_docker
    require_cmd k3d "Install it from https://k3d.io"
    require_cmd kubectl
    if zt_exists; then
        zt_reachable || { echo "Starting the existing $ZT_CLUSTER cluster..."; k3d cluster start "$ZT_CLUSTER" >/dev/null; }
    else
        local free
        free=$(awk '/^MemAvailable:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)
        if [ "${free:-0}" -gt 0 ] && [ "$free" -lt "$ZT_MIN_FREE_MB" ]; then
            unrunnable "only ${free} MiB of memory is available; the $ZT_CLUSTER cluster needs about ${ZT_MIN_FREE_MB} MiB."
        fi
        if (exec 3<>"/dev/tcp/127.0.0.1/$ZT_API_PORT") 2>/dev/null; then
            unrunnable "127.0.0.1:$ZT_API_PORT is in use; the $ZT_CLUSTER cluster's API server needs it."
        fi
        echo "Creating k3d cluster $ZT_CLUSTER (1 server; API on 127.0.0.1:$ZT_API_PORT; your kubectl context is left alone)..."
        k3d cluster create "$ZT_CLUSTER" \
            --image "$ZT_K3S_IMAGE" \
            --servers 1 --agents 0 --no-lb \
            --api-port "127.0.0.1:$ZT_API_PORT" \
            --k3s-arg '--disable=traefik@server:0' \
            --k3s-arg '--disable=servicelb@server:0' \
            --kubeconfig-update-default --kubeconfig-switch-context=false \
            --wait >/dev/null || unrunnable "k3d could not create the $ZT_CLUSTER cluster."
    fi
    wait_for 120 zt_reachable || unrunnable "the $ZT_CLUSTER API server did not come up."
    wait_for 180 kc -n kube-system rollout status deploy/coredns --timeout=5s \
        || unrunnable "CoreDNS on $ZT_CLUSTER did not become ready."
}

# ------------------------------------------------------------------ SPIRE ----

zt_spire() {
    local have
    have=$(kc -n spire get statefulset spire-server -o jsonpath='{.metadata.annotations.course/version}' 2>/dev/null || true)
    if [ "$have" != "$SPIRE_VERSION" ]; then
        echo "Installing SPIRE $SPIRE_VERSION (server and agent, namespace spire)..."
        sed "s/@SPIRE_VERSION@/$SPIRE_VERSION/g; s/@CLUSTER@/$ZT_CLUSTER/g" "$ZT_LIB_DIR/spire.yaml" \
            | kc apply -f - >/dev/null || unrunnable "applying the SPIRE manifests failed."
    fi
    kc -n spire rollout status statefulset/spire-server --timeout=300s >/dev/null \
        || unrunnable "the SPIRE server did not become ready (kubectl --context $DRILL_KUBE_CONTEXT -n spire get pods)."
    kc -n spire rollout status daemonset/spire-agent --timeout=300s >/dev/null \
        || unrunnable "the SPIRE agent did not become ready (kubectl --context $DRILL_KUBE_CONTEXT -n spire logs ds/spire-agent)."
    # The node alias: every agent attested by k8s_psat in this cluster, running as the
    # spire-agent ServiceAccount, is also known by this one ID. Workload entries use it as
    # their parent, so they don't depend on node UIDs.
    if ! zt_spire_cli entry show -spiffeID "spiffe://zt.example/ns/spire/sa/spire-agent" 2>/dev/null | grep -q 'Entry ID'; then
        zt_spire_cli entry create -node \
            -spiffeID "spiffe://zt.example/ns/spire/sa/spire-agent" \
            -selector "k8s_psat:cluster:$ZT_CLUSTER" \
            -selector "k8s_psat:agent_ns:spire" \
            -selector "k8s_psat:agent_sa:spire-agent" >/dev/null \
            || unrunnable "could not create the SPIRE node alias entry."
    fi
}

# zt_spire_cli <args...>: run the spire-server CLI inside the server pod.
zt_spire_cli() { kc -n spire exec spire-server-0 -c spire-server -- /opt/spire/bin/spire-server "$@"; }

# ------------------------------------------------------------------ Istio ----

_zt_istio_sha256() {
    case "$1" in
        linux-amd64) echo c227513cc33f90c84c303d50642eee987c3a9081a1a07ed8a989625503abc9e1 ;;
        linux-arm64) echo 6c264cd9f87c89d41caedaa42b36159ceebe7d41d8110ff140779311042258db ;;
        osx-amd64)   echo f6fc2512ca1484c51ba559753b9269335b61751abdbba09a90c0173492c58ebc ;;
        osx-arm64)   echo 018e79f7fa9292a3e1e7b35e9234106e852ea1f7b461a41e0b584dad41c4cd3a ;;
    esac
}

# zt_istioctl: print the path of a pinned istioctl (downloaded once into the cache).
zt_istioctl() {
    local os arch plat tgz
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=osx ;; *) unrunnable "no pinned istioctl for $(uname -s)." ;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) unrunnable "no pinned istioctl for $(uname -m)." ;; esac
    plat=$os-$arch
    if [ -x "$ZT_CACHE/istioctl-$ISTIO_VERSION" ]; then echo "$ZT_CACHE/istioctl-$ISTIO_VERSION"; return 0; fi
    require_cmd curl
    tgz=$(_zt_fetch "https://github.com/istio/istio/releases/download/$ISTIO_VERSION/istioctl-$ISTIO_VERSION-$plat.tar.gz" \
        "$(_zt_istio_sha256 "$plat")" "istioctl-$ISTIO_VERSION-$plat.tar.gz") || exit 2
    tar -xzf "$tgz" -C "$ZT_CACHE" istioctl || unrunnable "could not unpack $tgz."
    mv "$ZT_CACHE/istioctl" "$ZT_CACHE/istioctl-$ISTIO_VERSION"
    echo "$ZT_CACHE/istioctl-$ISTIO_VERSION"
}

zt_istio() {
    local have ictl
    have=$(kc -n istio-system get deploy istiod -o jsonpath='{.metadata.annotations.course/version}' 2>/dev/null || true)
    if [ "$have" != "$ISTIO_VERSION" ]; then
        ictl=$(zt_istioctl) || exit 2
        echo "Installing Istio $ISTIO_VERSION (minimal profile: istiod only, sidecar mode)..."
        "$ictl" install -y --context "$DRILL_KUBE_CONTEXT" \
            --set profile=minimal \
            --set meshConfig.defaultConfig.holdApplicationUntilProxyStarts=true \
            --set values.pilot.resources.requests.cpu=100m \
            --set values.pilot.resources.requests.memory=256Mi \
            --set values.global.proxy.resources.requests.cpu=10m \
            --set values.global.proxy.resources.requests.memory=40Mi >/dev/null 2>&1 \
            || unrunnable "istioctl install failed (try: $ictl install --context $DRILL_KUBE_CONTEXT --set profile=minimal)."
        kc -n istio-system annotate deploy istiod "course/version=$ISTIO_VERSION" --overwrite >/dev/null
    fi
    kc -n istio-system rollout status deploy/istiod --timeout=300s >/dev/null \
        || unrunnable "istiod did not become ready (kubectl --context $DRILL_KUBE_CONTEXT -n istio-system get pods)."
}

# Delete the cluster when no lesson namespace is left on it (or always, with FORCE=1).
zt_down_if_unused() {
    zt_exists || return 0
    local left=""
    if zt_reachable; then
        left=$(kc get ns -o name 2>/dev/null | sed 's#namespace/##' | grep '^m24-' | tr '\n' ' ')
    fi
    if [ -n "$left" ] && [ -z "${FORCE:-}" ]; then
        echo "Keeping cluster $ZT_CLUSTER: other lessons still use it ($left). FORCE=1 to delete anyway."
        return 0
    fi
    echo "Deleting k3d cluster $ZT_CLUSTER..."
    k3d cluster delete "$ZT_CLUSTER" >/dev/null 2>&1 || true
}
