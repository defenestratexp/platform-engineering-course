#!/usr/bin/env bash
# Shared helpers for the module 10 challenges that run on the `course-argo` cluster
# (l02, l03, l04). Source it AFTER lib/drill.sh:
#
#     DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
#     DRILL_KUBE_CONTEXT=k3d-course-argo
#     . "$DRILL_DIR/../../../lib/drill.sh"
#     . "$DRILL_DIR/../../lib-argo/common.sh"
#
# What it provides:
#   - pinned versions (k3s, Argo CD, Argo Rollouts)
#   - argo_up / argo_down: create or delete the dedicated k3d cluster `course-argo`
#     with Argo CD and an in-cluster read-only git server (git daemon)
#   - argo_repo_init: a bare repository the learner pushes to (kept in
#     ~/.local/state/course-argo/git), served to Argo CD at
#     git://git.course-git.svc.cluster.local/<name>.git
#   - small status helpers for Applications
#
# The cluster is separate from `practice` on purpose: Argo CD is cluster-wide, and
# nothing here should touch the cluster the other modules use. Every kubectl call
# goes through `kc`, which is pinned to the k3d-course-argo context.

ARGO_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DRILL_KUBE_CONTEXT=k3d-course-argo

ARGO_CLUSTER=course-argo
ARGO_CTX=k3d-course-argo
K3S_IMAGE=rancher/k3s:v1.35.5-k3s1
ARGOCD_VERSION=v3.6.4
ARGOCD_IMAGE=quay.io/argoproj/argocd:$ARGOCD_VERSION
ROLLOUTS_VERSION=v1.10.2
# Outside the course checkout on purpose: k3d bind-mounts this directory into the
# node when the cluster is created, and a mount can't follow a directory that is
# deleted and re-created.
ARGO_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/course-argo"
ARGO_GIT_DIR="$ARGO_STATE_DIR/git"
ARGO_GIT_URL_BASE="git://git.course-git.svc.cluster.local"
ARGO_MIN_FREE_MB=${ARGO_MIN_FREE_MB:-3000}

# ------------------------------------------------------------- cluster ----

argo_cluster_exists() { k3d cluster list "$ARGO_CLUSTER" >/dev/null 2>&1; }
argo_reachable() { kc get --raw /readyz >/dev/null 2>&1; }
argo_installed() {
    kc get crd applications.argoproj.io >/dev/null 2>&1 \
        && kc -n argocd get statefulset argocd-application-controller >/dev/null 2>&1
}

# For verify.sh: exit 2 if the shared cluster or Argo CD isn't there.
argo_require() {
    require_cmd kubectl
    require_cmd git
    argo_reachable || unrunnable "the cluster '$ARGO_CLUSTER' (context $ARGO_CTX) is not reachable. Run ./setup.sh (it creates the cluster), or: k3d cluster start $ARGO_CLUSTER"
    argo_installed || unrunnable "Argo CD is not installed on '$ARGO_CLUSTER'. Run ./setup.sh."
}

_argo_free_mb() { awk '/^MemAvailable:/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0; }

argo_up() {
    require_docker
    require_cmd k3d "Install it from https://k3d.io"
    require_cmd kubectl
    require_cmd git
    require_cmd curl
    mkdir -p "$ARGO_GIT_DIR"
    if argo_cluster_exists; then
        if ! argo_reachable; then
            echo "Starting the existing $ARGO_CLUSTER cluster..."
            k3d cluster start "$ARGO_CLUSTER" >/dev/null
        fi
    else
        local free; free=$(_argo_free_mb)
        if [ "$free" -gt 0 ] && [ "$free" -lt "$ARGO_MIN_FREE_MB" ]; then
            unrunnable "only ${free} MiB of memory is available; the $ARGO_CLUSTER cluster with Argo CD needs about ${ARGO_MIN_FREE_MB} MiB. Free some memory (or stop other clusters) and try again."
        fi
        echo "Creating k3d cluster $ARGO_CLUSTER (1 server, no agents; your current kubectl context is left alone)..."
        k3d cluster create "$ARGO_CLUSTER" \
            --image "$K3S_IMAGE" \
            --servers 1 --agents 0 --no-lb \
            --k3s-arg '--disable=traefik@server:0' \
            --k3s-arg '--disable=servicelb@server:0' \
            --volume "$ARGO_GIT_DIR:/srv/git@server:0" \
            --kubeconfig-update-default --kubeconfig-switch-context=false \
            --wait >/dev/null
    fi
    wait_for 120 argo_reachable || unrunnable "the $ARGO_CLUSTER API server did not come up."
    wait_for 120 kc -n kube-system rollout status deploy/coredns --timeout=5s \
        || unrunnable "CoreDNS on $ARGO_CLUSTER did not become ready."

    if ! argo_installed || [ "$(kc -n argocd get cm argocd-cm -o jsonpath='{.metadata.annotations.course/argocd-version}' 2>/dev/null)" != "$ARGOCD_VERSION" ]; then
        echo "Installing Argo CD $ARGOCD_VERSION..."
        kc create namespace argocd --dry-run=client -o yaml | kc apply -f - >/dev/null
        kc apply -n argocd --server-side --force-conflicts \
            -f "https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml" >/dev/null \
            || unrunnable "could not apply the Argo CD $ARGOCD_VERSION install manifest (network?)."
        _argo_configure
        kc -n argocd annotate cm argocd-cm "course/argocd-version=$ARGOCD_VERSION" --overwrite >/dev/null
    fi
    echo "Waiting for Argo CD to be ready (the first time pulls images, a few minutes)..."
    local d
    for d in argocd-repo-server argocd-server argocd-redis argocd-applicationset-controller; do
        kc -n argocd rollout status "deploy/$d" --timeout=600s >/dev/null \
            || unrunnable "Argo CD component $d did not become ready (kubectl -n argocd get pods)."
    done
    kc -n argocd rollout status statefulset/argocd-application-controller --timeout=600s >/dev/null \
        || unrunnable "the Argo CD application controller did not become ready."

    _argo_git_server
    echo "Cluster $ARGO_CLUSTER is ready: Argo CD $ARGOCD_VERSION, git server at $ARGO_GIT_URL_BASE/."
}

# Course settings on top of the stock install:
#  - reconcile every 20s instead of ~2-3 min, so pushes show up quickly
#  - the Application health check (removed from Argo CD in 1.8) so app-of-apps
#    sync waves wait for child Applications to be healthy (l03)
_argo_configure() {
    kc -n argocd patch cm argocd-cm --type merge -p "$(cat <<'JSON'
{"data": {
  "timeout.reconciliation": "20s",
  "timeout.reconciliation.jitter": "0s",
  "resource.customizations.health.argoproj.io_Application": "hs = {}\nhs.status = \"Progressing\"\nhs.message = \"\"\nif obj.status ~= nil and obj.status.health ~= nil then\n  hs.status = obj.status.health.status\n  if obj.status.health.message ~= nil then\n    hs.message = obj.status.health.message\n  end\nend\nreturn hs\n"
}}
JSON
)" >/dev/null
    # the controller and repo server read the reconciliation timeout at start-up
    kc -n argocd rollout restart statefulset/argocd-application-controller >/dev/null
    kc -n argocd rollout restart deploy/argocd-repo-server >/dev/null
}

# A read-only git daemon in namespace course-git. It runs from the Argo CD image
# (already pulled, and it ships git) and serves the bare repositories in
# ~/.local/state/course-argo/git, which k3d mounts into the node at /srv/git. You push to the
# bare repository on disk; Argo CD reads it over git://.
_argo_git_server() {
    kc apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: course-git
  labels: {course: platform-engineering}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: git
  namespace: course-git
spec:
  replicas: 1
  selector:
    matchLabels: {app: git}
  template:
    metadata:
      labels: {app: git}
    spec:
      containers:
        - name: git-daemon
          image: $ARGOCD_IMAGE
          command: ["git", "daemon", "--reuseaddr", "--export-all", "--informative-errors",
                    "--base-path=/srv/git", "--port=9418", "/srv/git"]
          env:
            # the repositories belong to your user on the host, not to this
            # container's user; tell git that's fine (read-only, local lab)
            - {name: GIT_CONFIG_COUNT, value: "1"}
            - {name: GIT_CONFIG_KEY_0, value: safe.directory}
            - {name: GIT_CONFIG_VALUE_0, value: "*"}
          ports:
            - {name: git, containerPort: 9418}
          readinessProbe:
            tcpSocket: {port: 9418}
            periodSeconds: 5
          resources:
            requests: {cpu: 10m, memory: 16Mi}
            limits: {memory: 128Mi}
          volumeMounts:
            - {name: repos, mountPath: /srv/git, readOnly: true}
      volumes:
        - name: repos
          hostPath: {path: /srv/git, type: Directory}
---
apiVersion: v1
kind: Service
metadata:
  name: git
  namespace: course-git
spec:
  selector: {app: git}
  ports:
    - {name: git, port: 9418, targetPort: git}
YAML
    kc -n course-git rollout status deploy/git --timeout=180s >/dev/null \
        || unrunnable "the in-cluster git server did not become ready (kubectl -n course-git get pods)."
    # The node must see the host directory; if it was deleted since the cluster was
    # created, the bind mount is stale and nothing pushed will reach Argo CD.
    date > "$ARGO_GIT_DIR/.mount-check"
    wait_for 10 kc -n course-git exec deploy/git -- test -e /srv/git/.mount-check \
        || unrunnable "the git server can't see $ARGO_GIT_DIR (it was removed after the cluster was created). Recreate the cluster: $ARGO_LIB_DIR/course-argo.sh down, then run setup.sh again."
}

argo_install_rollouts() {
    if [ "$(kc -n argo-rollouts get deploy argo-rollouts -o jsonpath='{.metadata.annotations.course/rollouts-version}' 2>/dev/null)" != "$ROLLOUTS_VERSION" ]; then
        echo "Installing Argo Rollouts $ROLLOUTS_VERSION..."
        kc create namespace argo-rollouts --dry-run=client -o yaml | kc apply -f - >/dev/null
        kc apply -n argo-rollouts --server-side --force-conflicts \
            -f "https://github.com/argoproj/argo-rollouts/releases/download/$ROLLOUTS_VERSION/install.yaml" >/dev/null \
            || unrunnable "could not apply the Argo Rollouts $ROLLOUTS_VERSION install manifest (network?)."
        kc -n argo-rollouts annotate deploy argo-rollouts "course/rollouts-version=$ROLLOUTS_VERSION" --overwrite >/dev/null
    fi
    kc -n argo-rollouts rollout status deploy/argo-rollouts --timeout=300s >/dev/null \
        || unrunnable "the Argo Rollouts controller did not become ready."
}

argo_down() {
    require_cmd k3d
    if argo_cluster_exists; then
        echo "Deleting k3d cluster $ARGO_CLUSTER..."
        k3d cluster delete "$ARGO_CLUSTER" >/dev/null
    fi
    rm -rf "$ARGO_STATE_DIR"
    echo "Cluster $ARGO_CLUSTER and its git repositories are gone."
}

# ---------------------------------------------------------------- git -----

argo_repo_url() { echo "$ARGO_GIT_URL_BASE/$1.git"; }
argo_repo_path() { echo "$ARGO_GIT_DIR/$1.git"; }
argo_repo_head() { git --git-dir="$(argo_repo_path "$1")" rev-parse --verify -q refs/heads/main; }

_course_git() { git -c user.name="Course Setup" -c user.email="setup@example.com" -c commit.gpgsign=false "$@"; }

# argo_repo_init <name> <starter_dir> <work_dir>
# Creates a fresh bare repository <name>.git from the starter files and clones it
# to <work_dir>, which is where the learner edits, commits and pushes.
argo_repo_init() {
    local name=$1 src=$2 work=$3 bare
    bare=$(argo_repo_path "$name")
    rm -rf "$bare"
    mkdir -p "$ARGO_GIT_DIR"
    git init -q --bare -b main "$bare"
    chmod -R a+rX "$bare"
    rm -rf "$work"
    git clone -q "$bare" "$work" 2>/dev/null
    cp -R "$src/." "$work/"
    (cd "$work" && git add -A && _course_git commit -q -m "Initial import" && git push -q origin main)
    chmod -R a+rX "$bare"
}

argo_repo_remove() { rm -rf "$(argo_repo_path "$1")"; }

# -------------------------------------------------------- applications ----

# Ask Argo CD to look at git now instead of at the next reconcile.
argo_refresh() { kc -n argocd annotate application "$1" argocd.argoproj.io/refresh=normal --overwrite >/dev/null 2>&1; }

# "<sync> <health> <revision> <last operation start>" for one Application.
argo_app_state() {
    kc -n argocd get application "$1" -o jsonpath='{.status.sync.status} {.status.health.status} {.status.sync.revision} {.status.operationState.startedAt}' 2>/dev/null
}
argo_app_synced_healthy() {
    local s; s=$(argo_app_state "$1")
    [ "$(echo "$s" | awk '{print $1" "$2}')" = "Synced Healthy" ]
}
