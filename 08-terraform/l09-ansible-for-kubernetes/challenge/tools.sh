#!/usr/bin/env bash
# Finds ansible-core and the kubernetes.core collection for this challenge.
#
# Uses, in this order:
#   1. a pinned toolchain already installed in .cache/ next to this file
#      (.cache/venv: ansible-core + the kubernetes Python client;
#       .cache/collections: kubernetes.core), or
#   2. ansible on PATH, if it already has kubernetes.core and the kubernetes Python
#      client.
# Otherwise setup.sh installs (1). Nothing is ever installed system-wide or in ~/.ansible.
#
#   ./tools.sh             print the export lines that put this toolchain in your shell:
#                          eval "$(./tools.sh)"
#   ./tools.sh --with-lint also install a pinned ansible-lint into .cache/venv (optional)
#   . ./tools.sh           (from setup.sh, verify.sh) defines need_ansible
#
# Offline with nothing usable installed: exit 2 (not runnable).

ANSIBLE_CORE_VERSION=2.20.12
KUBERNETES_PY_VERSION=35.0.0
JSONPATCH_VERSION=1.33
KUBERNETES_CORE_VERSION=6.6.0
ANSIBLE_LINT_VERSION=26.11.1

TOOLS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_CACHE="$TOOLS_DIR/.cache"
TOOLS_VENV="$TOOLS_CACHE/venv"
TOOLS_COLLECTIONS="$TOOLS_CACHE/collections"

_tools_die() {
    if declare -F unrunnable >/dev/null; then unrunnable "$*"; fi
    echo "NOT RUNNABLE: $*" >&2
    exit 2
}

_cache_ok() {
    [ -x "$TOOLS_VENV/bin/ansible-playbook" ] \
        && [ -f "$TOOLS_COLLECTIONS/ansible_collections/kubernetes/core/MANIFEST.json" ] \
        && "$TOOLS_VENV/bin/python" -c 'import kubernetes' >/dev/null 2>&1
}

_system_ok() {
    command -v ansible-playbook >/dev/null 2>&1 || return 1
    command -v ansible-galaxy >/dev/null 2>&1 || return 1
    ansible-galaxy collection list kubernetes.core 2>/dev/null | grep -q '^kubernetes\.core ' || return 1
    # The k8s modules run on the controller with the Python that runs Ansible.
    local py
    py=$(ansible localhost -i localhost, -c local -m ansible.builtin.debug -a var=ansible_playbook_python 2>/dev/null \
        | sed -n 's/.*"ansible_playbook_python": "\(.*\)".*/\1/p')
    [ -n "$py" ] && "$py" -c 'import kubernetes' >/dev/null 2>&1
}

_install() {
    command -v python3 >/dev/null 2>&1 || _tools_die "python3 is not installed."
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 12) else 1)' \
        || _tools_die "ansible-core $ANSIBLE_CORE_VERSION needs Python 3.12 or later (found $(python3 -V 2>&1)). Install a newer python3, or install ansible-core, the kubernetes Python client and the kubernetes.core collection yourself."
    mkdir -p "$TOOLS_CACHE"
    if [ ! -x "$TOOLS_VENV/bin/pip" ]; then
        rm -rf "$TOOLS_VENV"
        python3 -m venv "$TOOLS_VENV" >/dev/null 2>&1 \
            || { rm -rf "$TOOLS_VENV"; _tools_die "python3 -m venv failed. On Debian or Ubuntu install the python3-venv package."; }
    fi
    echo "  installing ansible-core $ANSIBLE_CORE_VERSION and kubernetes $KUBERNETES_PY_VERSION into .cache/venv (once)" >&2
    "$TOOLS_VENV/bin/pip" install --quiet --disable-pip-version-check --timeout 20 --retries 1 \
        "ansible-core==$ANSIBLE_CORE_VERSION" "kubernetes==$KUBERNETES_PY_VERSION" "jsonpatch==$JSONPATCH_VERSION" >&2 \
        || { rm -rf "$TOOLS_VENV"; _tools_die "pip could not install ansible-core and the kubernetes client (offline?). Retry with network access."; }
    echo "  installing kubernetes.core $KUBERNETES_CORE_VERSION into .cache/collections (once)" >&2
    "$TOOLS_VENV/bin/ansible-galaxy" collection install --force --timeout 30 -p "$TOOLS_COLLECTIONS" \
        "kubernetes.core:==$KUBERNETES_CORE_VERSION" >/dev/null 2>"$TOOLS_CACHE/galaxy.err" \
        || { rm -rf "$TOOLS_COLLECTIONS"; _tools_die "ansible-galaxy could not install kubernetes.core (offline?): $(tail -1 "$TOOLS_CACHE/galaxy.err")"; }
    rm -f "$TOOLS_CACHE/galaxy.err"
}

_use_cache() {
    case ":$PATH:" in *":$TOOLS_VENV/bin:"*) ;; *) PATH="$TOOLS_VENV/bin:$PATH" ;; esac
    export PATH
    export ANSIBLE_COLLECTIONS_PATH="$TOOLS_COLLECTIONS"
    # Newer cryptography releases warn about DSA on every ansible start; the warning is noise here.
    export PYTHONWARNINGS="ignore:DSA is deprecated${PYTHONWARNINGS:+,$PYTHONWARNINGS}"
    ANSIBLE_SOURCE=cache
}

# need_ansible [install]: sets PATH (and ANSIBLE_COLLECTIONS_PATH for the cached
# toolchain). With "install", installs the pinned toolchain if nothing usable exists.
need_ansible() {
    if _cache_ok; then _use_cache; return 0; fi
    if _system_ok; then ANSIBLE_SOURCE=system; return 0; fi
    [ "${1:-}" = install ] || _tools_die "ansible-core with the kubernetes.core collection is not available. Run ./setup.sh first."
    _install
    _cache_ok || _tools_die "the toolchain in .cache/ did not install cleanly. Delete .cache/ and run ./setup.sh again."
    _use_cache
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -euo pipefail
    need_ansible install
    if [ "${1:-}" = "--with-lint" ]; then
        [ "$ANSIBLE_SOURCE" = cache ] || _tools_die "--with-lint installs into .cache/venv, but you are using the ansible on PATH; install ansible-lint there instead."
        echo "  installing ansible-lint $ANSIBLE_LINT_VERSION into .cache/venv" >&2
        "$TOOLS_VENV/bin/pip" install --quiet --disable-pip-version-check --timeout 20 --retries 1 \
            "ansible-core==$ANSIBLE_CORE_VERSION" "ansible-lint==$ANSIBLE_LINT_VERSION" >&2 \
            || _tools_die "pip could not install ansible-lint (offline?)."
    fi
    if [ "$ANSIBLE_SOURCE" = cache ]; then
        printf 'export PATH="%s:$PATH"\n' "$TOOLS_VENV/bin"
        printf 'export ANSIBLE_COLLECTIONS_PATH="%s"\n' "$TOOLS_COLLECTIONS"
        printf 'export PYTHONWARNINGS="%s"\n' "$PYTHONWARNINGS"
    else
        echo "# using the ansible on PATH: $(command -v ansible-playbook)"
    fi
fi
