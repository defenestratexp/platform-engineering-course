# Shared helpers for the module 20 challenges. Source it AFTER lib/drill.sh:
#
#     DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
#     . "$DRILL_DIR/../../../lib/drill.sh"
#     . "$DRILL_DIR/../../lib-m20/venv.sh"
#
# Provides:
#   m20_require_python        exit 2 unless python3 is 3.12 or newer (with the venv module)
#   m20_venv_create REQFILE   create $DRILL_DIR/.venv and install exactly REQFILE into it
#                             (pinned versions). Re-runs only when REQFILE changes.
#   m20_venv_require REQFILE  for verify.sh: exit 2 unless that venv exists and is current
#   M20_PY                    the venv's python, after either of the two above
#
# Nothing is installed outside the challenge's .venv/ (git-ignored). pip downloads the
# pinned packages from PyPI the first time, so the first setup.sh needs network access;
# later runs reuse pip's cache.

m20_require_python() {
    require_cmd python3 "Install Python 3.12 or newer."
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 12) else 1)' 2>/dev/null \
        || unrunnable "python3 is $(python3 -c 'import platform; print(platform.python_version())' 2>/dev/null); this module needs 3.12 or newer."
    python3 -c 'import venv, ensurepip' 2>/dev/null \
        || unrunnable "python3 has no venv/ensurepip module. On Debian or Ubuntu: apt install python3-venv"
}

_m20_stamp() { sha256sum "$1" | cut -d' ' -f1; }

m20_venv_create() {
    local req=$1 venv="$DRILL_DIR/.venv"
    [ -f "$req" ] || unrunnable "missing $req"
    m20_require_python
    if [ -x "$venv/bin/python" ] && [ "$(cat "$venv/.m20-stamp" 2>/dev/null)" = "$(_m20_stamp "$req")" ]; then
        M20_PY="$venv/bin/python"
        return 0
    fi
    echo "Creating .venv/ and installing $(basename "$req") (pinned; needs network the first time)..."
    rm -rf "$venv"
    python3 -m venv "$venv" || unrunnable "python3 -m venv failed."
    "$venv/bin/python" -m pip install --disable-pip-version-check -q -r "$req" \
        || { rm -rf "$venv"; unrunnable "pip install -r $(basename "$req") failed (network?)."; }
    _m20_stamp "$req" >"$venv/.m20-stamp"
    M20_PY="$venv/bin/python"
}

m20_venv_require() {
    local req=$1 venv="$DRILL_DIR/.venv"
    m20_require_python
    [ -x "$venv/bin/python" ] && [ "$(cat "$venv/.m20-stamp" 2>/dev/null)" = "$(_m20_stamp "$req")" ] \
        || unrunnable "the challenge's .venv/ is missing or out of date. Run ./setup.sh."
    M20_PY="$venv/bin/python"
}
