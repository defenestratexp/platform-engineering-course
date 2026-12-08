#!/usr/bin/env bash
# Finds promtool, amtool and alertmanager for this challenge, downloading a pinned
# release into .cache/ next to this file when they are not on PATH.
#
#   ./tools.sh            download (if needed) and print where the tools are
#   . ./tools.sh          (from verify.sh) defines need_promtool, need_amtool,
#                         need_alertmanager; each sets PROMTOOL / AMTOOL / ALERTMANAGER
#
# Downloads are checked against the release's published SHA-256 before anything is
# extracted. With no network and no tool on PATH, verify.sh exits 2 (not runnable).

PROM_VERSION=3.16.0
AM_VERSION=0.35.1
TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_CACHE="$TOOLS_DIR/.cache"

_tools_sha256() {
    case "$1" in
        prometheus-3.16.0.linux-amd64.tar.gz)    echo 68727009472a2c02e1ff7f062fd5b3e637285bffc8fc2d340c76fb449d6e0f34 ;;
        prometheus-3.16.0.linux-arm64.tar.gz)    echo fd8571b8162f4020232d886f17340bcf92e1722985ae3b4c1d096157826c0fbe ;;
        prometheus-3.16.0.darwin-amd64.tar.gz)   echo 998fb3301c1d77452bdfc481f61353e2e4a3b16c97a6b725c2b7beee5464c8c2 ;;
        prometheus-3.16.0.darwin-arm64.tar.gz)   echo f7c71b553316f822bdd860a3ea527ebefb2f8e944e5b7dfd419ae2653cf3ba01 ;;
        alertmanager-0.35.1.linux-amd64.tar.gz)  echo 626bb9ae4486e14044705a6d6a0394f2ad8e3bf40df918f18f15b3d3775aa069 ;;
        alertmanager-0.35.1.linux-arm64.tar.gz)  echo 780c75de6941bcb31f2663679d190c9b62a714f5de5fb1e449213b4240e1279c ;;
        alertmanager-0.35.1.darwin-amd64.tar.gz) echo cf13ed90ced6bbde4d5d4ada0dfe43a71a6c12eff4065755492826468b0d396a ;;
        alertmanager-0.35.1.darwin-arm64.tar.gz) echo c4d75dabccde271a4cb9d1df07386776070c0c60bc4e3e9888278067bba43455 ;;
    esac
}

_tools_die() {
    # Inside verify.sh, drill.sh's unrunnable (exit 2) is defined; standalone, exit 2 too.
    if declare -F unrunnable >/dev/null; then unrunnable "$*"; fi
    echo "NOT RUNNABLE: $*" >&2
    exit 2
}

_tools_platform() {
    local os arch
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) _tools_die "no pinned Prometheus build for $(uname -s); put promtool and amtool on PATH." ;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) _tools_die "no pinned Prometheus build for $(uname -m); put promtool and amtool on PATH." ;; esac
    echo "$os-$arch"
}

# _tools_fetch <project> <version> <binary>: extract one binary from a release tarball.
_tools_fetch() {
    local project=$1 version=$2 bin=$3 plat name want got tmp
    plat=$(_tools_platform) || exit 2
    name="$project-$version.$plat.tar.gz"
    want=$(_tools_sha256 "$name")
    [ -n "$want" ] || _tools_die "no pinned checksum for $name."
    command -v curl >/dev/null 2>&1 || _tools_die "'$bin' is not installed and curl is missing, so it cannot be downloaded."
    mkdir -p "$TOOLS_CACHE/bin"
    tmp=$(mktemp -d)
    echo "  downloading $name (once; cached in .cache/)" >&2
    if ! curl -fsSL --retry 2 --connect-timeout 10 -o "$tmp/$name" \
        "https://github.com/prometheus/$project/releases/download/v$version/$name"; then
        rm -rf "$tmp"
        _tools_die "'$bin' is not on PATH and the download failed (offline?). Install $project $version or retry with network."
    fi
    if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$tmp/$name" | cut -d' ' -f1)
    else got=$(shasum -a 256 "$tmp/$name" | cut -d' ' -f1); fi
    if [ "$got" != "$want" ]; then
        rm -rf "$tmp"
        _tools_die "checksum mismatch for $name (got $got). Not using it."
    fi
    tar -xzf "$tmp/$name" -C "$tmp" "$project-$version.$plat/$bin" \
        && mv "$tmp/$project-$version.$plat/$bin" "$TOOLS_CACHE/bin/$bin-$version"
    rm -rf "$tmp"
    [ -x "$TOOLS_CACHE/bin/$bin-$version" ] || _tools_die "could not extract $bin from $name."
}

# _tools_find <var> <binary> <project> <version>
_tools_find() {
    local var=$1 bin=$2 project=$3 version=$4 path
    if path=$(command -v "$bin" 2>/dev/null); then
        printf -v "$var" '%s' "$path"; return 0
    fi
    [ -x "$TOOLS_CACHE/bin/$bin-$version" ] || _tools_fetch "$project" "$version" "$bin"
    printf -v "$var" '%s' "$TOOLS_CACHE/bin/$bin-$version"
}

need_promtool()     { _tools_find PROMTOOL promtool prometheus "$PROM_VERSION"; }
need_amtool()       { _tools_find AMTOOL amtool alertmanager "$AM_VERSION"; }
need_alertmanager() { _tools_find ALERTMANAGER alertmanager alertmanager "$AM_VERSION"; }

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    for t in ${TOOLS_WANTED:-promtool}; do
        case $t in
            promtool) need_promtool; echo "promtool:     $PROMTOOL" ;;
            amtool) need_amtool; echo "amtool:       $AMTOOL" ;;
            alertmanager) need_alertmanager; echo "alertmanager: $ALERTMANAGER" ;;
        esac
    done
fi
