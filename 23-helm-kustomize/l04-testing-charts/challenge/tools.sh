#!/usr/bin/env bash
# Finds kubeconform and the helm-unittest plugin for this challenge, downloading a pinned
# release into .cache/ next to this file when they are not already installed. Nothing is
# installed system-wide and nothing needs sudo.
#
#   ./tools.sh            download (if needed) and print what to use
#   . ./tools.sh          (from ci.sh or verify.sh) defines:
#                           need_kubeconform    sets KUBECONFORM to a kubeconform binary
#                           need_helm_unittest  makes `helm unittest` work, exporting
#                                               HELM_PLUGINS=.cache/helm-plugins if needed
#
# Downloads are checked against the release's published SHA-256 before anything is
# extracted. With no network and no tool installed, these exit 2 (not runnable).

KUBECONFORM_VERSION=0.8.0
UNITTEST_VERSION=1.3.0
TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_CACHE="$TOOLS_DIR/.cache"

_tools_sha256() {
    case "$1" in
        kubeconform-linux-amd64.tar.gz)        echo 9bc2bffbf71f261128533edaf912153948b7ff238f9a531ae6d34466ec287883 ;;
        kubeconform-linux-arm64.tar.gz)        echo 1f53fc8e81258197a35e8603054162a5af1de8c5af13746c71ab680d9534ed87 ;;
        kubeconform-darwin-amd64.tar.gz)       echo 71dbc87ac9f24099a62b93570e65aa06312ba6ac8aea63b7f86e9d999edf5a92 ;;
        kubeconform-darwin-arm64.tar.gz)       echo f84f4dfbebf4a6b0b230385fa065a39ea35e02608c2b50d025dcf64775a69d67 ;;
        helm-unittest-linux-amd64-1.3.0.tgz)   echo 086174ce86e866266a70d1144764a8eac7dc04b9825141df09df0900773b040a ;;
        helm-unittest-linux-arm64-1.3.0.tgz)   echo 166bb056a03bd3d06bd7621157c01a3d386b17461a0a0f776311fe2670346e52 ;;
        helm-unittest-macos-amd64-1.3.0.tgz)   echo e2d5c73ee7d09b26676ea4470777ee2aeaa59d12600551a20fef14a1a5d8de08 ;;
        helm-unittest-macos-arm64-1.3.0.tgz)   echo 8935d30523bcfe29775ea0a42aa2a3947cc409a5a9037a92b2aaaa2430bfd5c4 ;;
    esac
}

_tools_die() {
    if declare -F unrunnable >/dev/null; then unrunnable "$*"; fi
    echo "NOT RUNNABLE: $*" >&2
    exit 2
}

# _tools_platform <style>: "go" gives linux/darwin-amd64/arm64, "unittest" gives linux/macos-...
_tools_platform() {
    local os arch
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) _tools_die "no pinned build for $(uname -s); install kubeconform and helm-unittest yourself." ;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) _tools_die "no pinned build for $(uname -m); install kubeconform and helm-unittest yourself." ;; esac
    [ "$1" = unittest ] && [ "$os" = darwin ] && os=macos
    echo "$os-$arch"
}

# _tools_download <url> <file name> <dest dir>: download and check the pinned checksum
_tools_download() {
    local url=$1 name=$2 dest=$3 want got
    want=$(_tools_sha256 "$name")
    [ -n "$want" ] || _tools_die "no pinned checksum for $name."
    command -v curl >/dev/null 2>&1 || _tools_die "curl is missing, so $name cannot be downloaded."
    echo "  downloading $name (once; cached in .cache/)" >&2
    curl -fsSL --retry 2 --connect-timeout 10 -o "$dest/$name" "$url" \
        || _tools_die "downloading $name failed (offline?)."
    if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$dest/$name" | cut -d' ' -f1)
    else got=$(shasum -a 256 "$dest/$name" | cut -d' ' -f1); fi
    [ "$got" = "$want" ] || _tools_die "checksum mismatch for $name (got $got). Not using it."
}

need_kubeconform() {
    local p plat tmp
    if p=$(command -v kubeconform 2>/dev/null); then KUBECONFORM=$p; return 0; fi
    KUBECONFORM="$TOOLS_CACHE/bin/kubeconform-$KUBECONFORM_VERSION"
    [ -x "$KUBECONFORM" ] && return 0
    plat=$(_tools_platform go) || exit 2
    mkdir -p "$TOOLS_CACHE/bin"; tmp=$(mktemp -d)
    _tools_download "https://github.com/yannh/kubeconform/releases/download/v$KUBECONFORM_VERSION/kubeconform-$plat.tar.gz" \
        "kubeconform-$plat.tar.gz" "$tmp"
    tar -xzf "$tmp/kubeconform-$plat.tar.gz" -C "$tmp" kubeconform && mv "$tmp/kubeconform" "$KUBECONFORM"
    rm -rf "$tmp"
    [ -x "$KUBECONFORM" ] || _tools_die "could not extract kubeconform."
}

need_helm_unittest() {
    local plat tmp dir="$TOOLS_CACHE/helm-plugins/unittest"
    command -v helm >/dev/null 2>&1 || _tools_die "helm is not installed."
    if helm plugin list 2>/dev/null | awk 'NR > 1 {print $1}' | grep -qx unittest; then return 0; fi
    if [ ! -f "$dir/plugin.yaml" ]; then
        plat=$(_tools_platform unittest) || exit 2
        mkdir -p "$dir"; tmp=$(mktemp -d)
        _tools_download "https://github.com/helm-unittest/helm-unittest/releases/download/v$UNITTEST_VERSION/helm-unittest-$plat-$UNITTEST_VERSION.tgz" \
            "helm-unittest-$plat-$UNITTEST_VERSION.tgz" "$tmp"
        tar -xzf "$tmp/helm-unittest-$plat-$UNITTEST_VERSION.tgz" -C "$dir"
        rm -rf "$tmp"
    fi
    export HELM_PLUGINS="$TOOLS_CACHE/helm-plugins"
    helm unittest --help >/dev/null 2>&1 || _tools_die "helm unittest does not run from $HELM_PLUGINS."
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    need_kubeconform;   echo "kubeconform:   $KUBECONFORM"
    need_helm_unittest; echo "helm unittest: ok${HELM_PLUGINS:+ (HELM_PLUGINS=$HELM_PLUGINS)}"
fi
