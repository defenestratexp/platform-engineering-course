#!/usr/bin/env bash
# Finds cosign for this challenge: from PATH if it is there, otherwise a pinned release
# downloaded once into .cache/ next to this file and checked against its published
# SHA-256 before it is used.
#
#   ./tools.sh       download (if needed) and print where cosign is
#   . ./tools.sh     (from setup.sh, verify.sh, admit.sh) defines need_cosign, which sets COSIGN
#
# Offline with no cosign on PATH and nothing cached: exit 2 (not runnable).

COSIGN_VERSION=3.1.6
TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_CACHE="$TOOLS_DIR/.cache"

_cosign_sha256() {
    case "$1" in
        cosign-linux-amd64)  echo 318a99ade4156a0c4113aa983b46c0a0830fa7896a096c63121ee47b610a94c6 ;;
        cosign-linux-arm64)  echo bbb2ebc765f483cf9fac42da8763dddc2b55b350ee12ea0c44a520a6d6d52334 ;;
        cosign-darwin-amd64) echo a91eebd5824c1d40a2f3fb730a65f470ec0acf99e5c63dc7b79c322eeb9b5549 ;;
        cosign-darwin-arm64) echo 0ce6045c42e9f21427b3a8b70d54b130ca35cdd88a38358cc303fc6fec7366ba ;;
    esac
}
_tools_die() {
    if declare -F unrunnable >/dev/null; then unrunnable "$*"; fi
    echo "NOT RUNNABLE: $*" >&2
    exit 2
}
_cosign_fetch() {
    local os arch name want got tmp
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) _tools_die "no pinned cosign build for $(uname -s); put cosign on PATH." ;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) _tools_die "no pinned cosign build for $(uname -m); put cosign on PATH." ;; esac
    name="cosign-$os-$arch"
    want=$(_cosign_sha256 "$name")
    command -v curl >/dev/null 2>&1 || _tools_die "cosign is not installed and curl is missing, so it cannot be downloaded."
    mkdir -p "$TOOLS_CACHE"
    tmp=$(mktemp -d)
    echo "  downloading cosign v$COSIGN_VERSION (once; cached in .cache/)" >&2
    if ! curl -fsSL --retry 2 --connect-timeout 10 -o "$tmp/$name" \
        "https://github.com/sigstore/cosign/releases/download/v$COSIGN_VERSION/$name"; then
        rm -rf "$tmp"
        _tools_die "cosign is not on PATH and the download failed (offline?). Install cosign or retry with network."
    fi
    if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$tmp/$name" | cut -d' ' -f1)
    else got=$(shasum -a 256 "$tmp/$name" | cut -d' ' -f1); fi
    if [ "$got" != "$want" ]; then
        rm -rf "$tmp"
        _tools_die "checksum mismatch for $name (got $got). Not using it."
    fi
    chmod +x "$tmp/$name" && mv "$tmp/$name" "$TOOLS_CACHE/cosign-$COSIGN_VERSION"
    rm -rf "$tmp"
}
need_cosign() {
    if COSIGN=$(command -v cosign 2>/dev/null); then return 0; fi
    [ -x "$TOOLS_CACHE/cosign-$COSIGN_VERSION" ] || _cosign_fetch
    COSIGN="$TOOLS_CACHE/cosign-$COSIGN_VERSION"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    need_cosign
    echo "cosign: $COSIGN"
fi
