#!/usr/bin/env bash
# Finds terraform for this challenge, downloading a pinned release into .cache/ next to this
# file when it is not on PATH (or is older than the configuration needs).
#
#   ./tools.sh            download (if needed) and print which terraform will be used
#   . ./tools.sh          (from setup.sh / verify.sh) defines need_terraform, which sets TERRAFORM
#
# The download is checked against the release's published SHA-256 before it is unpacked.
# Nothing is installed system-wide. With no network and no usable terraform, verify.sh
# exits 2 (not runnable). `terraform init` then downloads the pinned Google provider once
# (into .cache/plugins/); after that, plans need no network and no credentials.

TF_VERSION=1.17.2
TF_MIN=1.9.0
TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_CACHE="$TOOLS_DIR/.cache"

_tf_sha256() {
    case "$1" in
        terraform_1.17.2_linux_amd64.zip)  echo e6f16b2f0b137ee5729caa8c4e79a3bae4ee261acd198a1fcfa8584a6296605b ;;
        terraform_1.17.2_linux_arm64.zip)  echo 858e08c181a76b6b223e8c767a8e983922eebe2d062db949a2de66ce040c368c ;;
        terraform_1.17.2_darwin_amd64.zip) echo 66b472dcc36cf770d83757ed4d002c476174842c05c68637b40a7e99519cf3e1 ;;
        terraform_1.17.2_darwin_arm64.zip) echo da0c7ef278a911347862758e7573a5907365e66485c2637cf5c217c5e227992e ;;
    esac
}

_tf_die() {
    if declare -F unrunnable >/dev/null; then unrunnable "$*"; fi
    echo "NOT RUNNABLE: $*" >&2
    exit 2
}

_tf_platform() {
    local os arch
    case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) _tf_die "no pinned terraform build for $(uname -s); put terraform >= $TF_MIN on PATH." ;; esac
    case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) _tf_die "no pinned terraform build for $(uname -m); put terraform >= $TF_MIN on PATH." ;; esac
    echo "${os}_${arch}"
}

_tf_new_enough() {
    local v
    v=$("$1" version -json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["terraform_version"])' 2>/dev/null) || return 1
    python3 -c 'import sys; a=[int(x) for x in sys.argv[1].split("-")[0].split(".")]; b=[int(x) for x in sys.argv[2].split(".")]; sys.exit(0 if a >= b else 1)' "$v" "$TF_MIN"
}

_tf_fetch() {
    local plat name want got tmp
    plat=$(_tf_platform) || exit 2
    name="terraform_${TF_VERSION}_${plat}.zip"
    want=$(_tf_sha256 "$name")
    [ -n "$want" ] || _tf_die "no pinned checksum for $name."
    command -v curl >/dev/null 2>&1 || _tf_die "terraform is not installed and curl is missing, so it cannot be downloaded."
    mkdir -p "$TOOLS_CACHE/bin"
    tmp=$(mktemp -d)
    echo "  downloading $name (once; cached in .cache/)" >&2
    if ! curl -fsSL --retry 2 --connect-timeout 10 -o "$tmp/$name" \
        "https://releases.hashicorp.com/terraform/$TF_VERSION/$name"; then
        rm -rf "$tmp"
        _tf_die "terraform is not on PATH and the download failed (offline?). Install terraform >= $TF_MIN or retry with network."
    fi
    if command -v sha256sum >/dev/null 2>&1; then got=$(sha256sum "$tmp/$name" | cut -d' ' -f1)
    else got=$(shasum -a 256 "$tmp/$name" | cut -d' ' -f1); fi
    if [ "$got" != "$want" ]; then
        rm -rf "$tmp"
        _tf_die "checksum mismatch for $name (got $got). Not using it."
    fi
    python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extract("terraform", sys.argv[2])' "$tmp/$name" "$tmp" \
        && chmod +x "$tmp/terraform" && mv "$tmp/terraform" "$TOOLS_CACHE/bin/terraform-$TF_VERSION"
    rm -rf "$tmp"
    [ -x "$TOOLS_CACHE/bin/terraform-$TF_VERSION" ] || _tf_die "could not unpack terraform from $name."
}

need_terraform() {
    local path
    if path=$(command -v terraform 2>/dev/null) && _tf_new_enough "$path"; then
        TERRAFORM=$path; return 0
    fi
    [ -x "$TOOLS_CACHE/bin/terraform-$TF_VERSION" ] || _tf_fetch
    TERRAFORM="$TOOLS_CACHE/bin/terraform-$TF_VERSION"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    need_terraform
    echo "terraform: $TERRAFORM ($("$TERRAFORM" version | head -1))"
fi
