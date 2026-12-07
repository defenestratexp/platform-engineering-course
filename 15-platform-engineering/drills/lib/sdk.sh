#!/usr/bin/env bash
# Helpers for the platform-sdk exercises. Sourced by each verify.sh AFTER lib/drill.sh:
#
#     DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
#     . "$DRILL_DIR/../../../lib/drill.sh"
#     . "$DRILL_DIR/../lib/sdk.sh"
#
# The verifiers work on a scratch COPY of your code, so nothing they do (go generate,
# injected test files, mutations) touches your working tree.
#
# Environment (each one names where YOUR code lives; override to point elsewhere):
#   SHIPIT_SDK_DIR   your Go SDK repo (p2, p3)               default ~/src/shipit-go
#   TOOLENV_DIR      your toolenv launcher repo (p4)         default ~/src/toolenv
#   JENKINS_LIB_DIR  your Jenkins shared library repo (p5)   default p5's work/jenkins-shared-lib
#   TF_MODULES_DIR   your Terraform module library (p6)      default p6's work/tf-modules
#   TEMPLATE_DIR     your service template repo (p7)         default ~/src/service-template

SHIPIT_SDK_DIR=${SHIPIT_SDK_DIR:-$HOME/src/shipit-go}
TOOLENV_DIR=${TOOLENV_DIR:-$HOME/src/toolenv}
JENKINS_LIB_DIR=${JENKINS_LIB_DIR:-$DRILL_DIR/../p5-jenkins-lib-release/work/jenkins-shared-lib}
TF_MODULES_DIR=${TF_MODULES_DIR:-$DRILL_DIR/../p6-tf-module-policy/work/tf-modules}
TEMPLATE_DIR=${TEMPLATE_DIR:-$HOME/src/service-template}

SDK_TMP=$(mktemp -d)
sdk_cleanup() { chmod -R u+w "$SDK_TMP" 2>/dev/null; rm -rf "$SDK_TMP"; }
trap sdk_cleanup EXIT

require_go() {
    require_cmd go "Install Go 1.26 or later (go.dev/doc/install)."
    local minor; minor=$(go env GOVERSION | sed -E 's/^go1\.([0-9]+).*/\1/')
    [ "${minor:-0}" -ge 26 ] 2>/dev/null || unrunnable "Go $(go env GOVERSION) is too old; need 1.26+ (oapi-codegen v2.9 needs it to build)."
}

# scratch_copy <src-dir> <name>: copies a working tree (with .git) into the scratch dir
# and prints the copy's path.
scratch_copy() {
    local src=$1 dst="$SDK_TMP/$2"
    [ -d "$src" ] || unrunnable "$src does not exist."
    mkdir -p "$dst"; cp -a "$src/." "$dst/"
    printf '%s\n' "$dst"
}

# step "<what>" <command...>: runs a command quietly; on failure prints its last lines and fails.
step() {
    local what=$1; shift
    local log="$SDK_TMP/step.log"
    if "$@" >"$log" 2>&1; then info "ok: $what"; return 0; fi
    tail -n 25 "$log" >&2
    fail "$what"
}
