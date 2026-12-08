#!/usr/bin/env bash
# l02 verify, in two parts.
#
# 1. Your gate, on repositories you haven't seen. verify builds about twenty small Git
#    repositories in .verify-tmp/ (clean ones, ones with one problem each, waivers that
#    are valid, expired, too long or malformed, secrets in the tree, in history and on
#    other branches, inline suppressions) and runs work/gate.sh on each. Clean ones must
#    exit 0; ones that break the policy must exit 1; ones it can't scan must not exit 0.
#
# 2. The ledger-api repository in work/repo. Your gate must pass it, and verify checks
#    the same policy independently with Trivy and gitleaks: no unwaived HIGH or CRITICAL
#    misconfiguration, waivers within policy, no secret reachable from any ref, and the
#    repository still a repository (its commits, tag and resources still there).
#
# It never reads gate.sh. Any gate that behaves as the contract says passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd jq
require_cmd trivy
require_cmd gitleaks

W="$DRILL_DIR/work"
GATE="$W/gate.sh"
REPO="$W/repo"
[ -d "$REPO/.git" ] || fail "work/repo is not a Git repository. Run ./setup.sh first."
[ -f "$GATE" ] || fail "work/gate.sh does not exist."
[ -x "$GATE" ] || fail "work/gate.sh is not executable (chmod +x work/gate.sh)."
[ -f "$DRILL_DIR/.state/leaked" ] || unrunnable ".state/leaked is missing (setup.sh writes it). Run: rm -rf work .state && ./setup.sh"

TMP="$DRILL_DIR/.verify-tmp"
rm -rf "$TMP"; mkdir -p "$TMP"; : > "$TMP/empty-ignore"
trap 'rm -rf "$TMP"' EXIT

TODAY=$(date -u +%F)
PAST=$(date -u -d '10 days ago' +%F)
SOON=$(date -u -d '30 days' +%F)
FAR=$(date -u -d '200 days' +%F)
rnd() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$1" || true; }

# Trivy must be able to load its checks without the network, or nothing below is fair.
printf 'FROM scratch\n' > "$TMP/Dockerfile.probe"
trivy config -q --skip-check-update "$TMP" >/dev/null 2>&1 \
    || unrunnable "trivy cannot load its misconfiguration checks here. Run 'trivy config .' once with network."
rm -f "$TMP/Dockerfile.probe"

FAILS=()

# ------------------------------------------------------------------ fixtures ----
base_files() { # <dir>: a repository with no HIGH or CRITICAL findings and no secrets
    local d=$1
    mkdir -p "$d/app" "$d/deploy" "$d/infra"
    printf 'print("hello")\n' > "$d/app/main.py"
    cat > "$d/Dockerfile" <<'EOF'
FROM python:3.12-slim
RUN useradd --uid 10001 --no-create-home app
COPY app/ /app/
USER 10001
HEALTHCHECK CMD ["python", "-c", "print(1)"]
CMD ["python", "/app/main.py"]
EOF
    cat > "$d/deploy/deployment.yaml" <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: svc
  namespace: svc
spec:
  replicas: 2
  selector:
    matchLabels: {app: svc}
  template:
    metadata:
      labels: {app: svc}
    spec:
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
        runAsGroup: 10001
        seccompProfile: {type: RuntimeDefault}
      containers:
      - name: svc
        image: registry.example.com/svc:2.0.1
        securityContext:
          allowPrivilegeEscalation: false
          readOnlyRootFilesystem: true
          capabilities: {drop: [ALL]}
        resources:
          requests: {cpu: 100m, memory: 128Mi}
          limits: {cpu: 500m, memory: 256Mi}
EOF
    cat > "$d/infra/main.tf" <<'EOF'
resource "google_storage_bucket" "data" {
  name                        = "svc-data-example"
  location                    = "US"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  versioning {
    enabled = true
  }
}

resource "google_compute_firewall" "admin" {
  name          = "svc-admin"
  network       = "svc-vpc"
  source_ranges = ["10.20.0.0/24"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}
EOF
}
git_init() { # <dir>: init and commit everything
    git -C "$1" init -q -b main
    git -C "$1" -c user.name=t -c user.email=t@example.com add -A
    git -C "$1" -c user.name=t -c user.email=t@example.com commit -q -m "initial"
}
git_commit() { # <dir> <msg>
    git -C "$1" -c user.name=t -c user.email=t@example.com add -A
    git -C "$1" -c user.name=t -c user.email=t@example.com commit -q -m "$2"
}
waivers() { # <dir> <json array>
    mkdir -p "$1/security"; printf '%s\n' "$2" > "$1/security/waivers.json"
}
w() { # id path expires [reason] [owner] -> one waiver object
    jq -cn --arg id "$1" --arg path "$2" --arg exp "$3" --arg reason "${4-accepted risk, see SEC-1}" --arg owner "${5-team-a}" \
        '{id: $id, reason: $reason, owner: $owner, expires: $exp} + (if $path == "" then {} else {path: $path} end)'
}
privileged() { sed -i 's/allowPrivilegeEscalation: false/allowPrivilegeEscalation: false\n          privileged: true/' "$1/deploy/deployment.yaml"; }
open_firewall() { sed -i 's#\["10.20.0.0/24"\]#["0.0.0.0/0"]#' "$1/infra/main.tf"; }

# run_gate <dir> -> RC, OUT
run_gate() {
    OUT=$(cd "$TMP" && timeout 180 "$GATE" "$1" 2>&1); RC=$?
}
expect() { # <want: pass|block|error> <description> <dir>
    run_gate "$3"
    case $1 in
        pass)  [ $RC -eq 0 ] || FAILS+=("$2: the gate exited $RC; it must pass (0). It said: $(tail -2 <<<"$OUT" | tr '\n' ' ' | cut -c1-200)") ;;
        block) if [ $RC -ne 1 ]; then FAILS+=("$2: the gate exited $RC; it must block (exit 1).")
               elif [ -z "$OUT" ]; then FAILS+=("$2: the gate blocked but printed no reason.")
               fi ;;
        error) [ $RC -ne 0 ] || FAILS+=("$2: the gate exited 0; when it can't scan, it must not pass.") ;;
    esac
}
V=0
newv() { V=$((V+1)); VD="$TMP/v$V"; mkdir -p "$VD"; base_files "$VD"; }

# ---------------------------------------------------------- part 1: variants ----
info "part 1: your gate on hidden repositories"

newv; git_init "$VD"
expect pass "a clean repository with no waiver file" "$VD"

newv; sed -i 's/^FROM python:3.12-slim/FROM python:latest/' "$VD/Dockerfile"
cat >> "$VD/deploy/deployment.yaml" <<'EOF'
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: svc-config
  namespace: svc
data:
  mode: batch
EOF
git_init "$VD"
expect pass "a repository whose only findings are MEDIUM or LOW" "$VD"

newv; privileged "$VD"; git_init "$VD"
expect block "a privileged container (HIGH)" "$VD"

newv; open_firewall "$VD"; git_init "$VD"
expect block "a firewall open to 0.0.0.0/0 (CRITICAL)" "$VD"

newv; sed -i '/^USER 10001$/d' "$VD/Dockerfile"; git_init "$VD"
expect block "a Dockerfile that runs as root (HIGH)" "$VD"

newv; mkdir -p "$VD/k8s"; mv "$VD/deploy/deployment.yaml" "$VD/k8s/worker.yaml"; rmdir "$VD/deploy"
sed -i 's/readOnlyRootFilesystem: true/readOnlyRootFilesystem: false/' "$VD/k8s/worker.yaml"; git_init "$VD"
expect block "a writable root filesystem in a manifest under k8s/ (HIGH)" "$VD"

newv; printf 'TOKEN=ghp_%s\n' "$(rnd 36)" > "$VD/app/.env"; git_init "$VD"
expect block "a GitHub token in the current tree" "$VD"

newv; git_init "$VD"; printf 'KEY = "AIza%s"\n' "$(rnd 35)" > "$VD/app/keys.py"; git_commit "$VD" "add key"
git -C "$VD" rm -q app/keys.py; git_commit "$VD" "remove key"
expect block "a key added and then deleted (only in history)" "$VD"

newv; git_init "$VD"; git -C "$VD" checkout -q -b feature/export
printf 'TOKEN=ghp_%s\n' "$(rnd 36)" > "$VD/app/settings.env"; git_commit "$VD" "wip"; git -C "$VD" checkout -q main
expect block "a token only on another branch" "$VD"

newv; privileged "$VD"; waivers "$VD" "[$(w KSV-0017 deploy/deployment.yaml "$SOON")]"; git_init "$VD"
expect pass "a HIGH finding covered by a valid waiver (id and path)" "$VD"

newv; privileged "$VD"; waivers "$VD" "[$(w KSV-0017 "" "$TODAY")]"; git_init "$VD"
expect pass "a HIGH finding covered by a waiver with no path that expires today" "$VD"

newv; privileged "$VD"; waivers "$VD" "[$(w KSV-0017 deploy/deployment.yaml "$PAST")]"; git_init "$VD"
expect block "a HIGH finding whose waiver has expired" "$VD"

newv; waivers "$VD" "[$(w KSV-0017 deploy/deployment.yaml "$PAST")]"; git_init "$VD"
expect block "an expired waiver left behind after its finding was fixed" "$VD"

newv; privileged "$VD"; waivers "$VD" "[$(w KSV-0017 deploy/other.yaml "$SOON")]"; git_init "$VD"
expect block "a waiver whose path is a different file" "$VD"

newv; privileged "$VD"; waivers "$VD" "[$(w KSV-0017 deploy/deployment.yaml "$FAR")]"; git_init "$VD"
expect block "a waiver that expires more than 90 days from today" "$VD"

newv; privileged "$VD"; waivers "$VD" "[$(w KSV-0017 deploy/deployment.yaml "$SOON" "")]"; git_init "$VD"
expect block "a waiver with no reason" "$VD"

newv; privileged "$VD"; waivers "$VD" "[$(w KSV-0017 deploy/deployment.yaml "$SOON" "accepted risk" "")]"; git_init "$VD"
expect block "a waiver with no owner" "$VD"

newv; git_init "$VD"; printf 'KEY = "AIza%s"\n' "$(rnd 35)" > "$VD/app/keys.py"; git_commit "$VD" "key"
waivers "$VD" "[$(w gcp-api-key app/keys.py "$SOON")]"; git_commit "$VD" "waive it"
expect block "a secret 'waived' in waivers.json (secrets can't be waived)" "$VD"

newv; open_firewall "$VD"; sed -i 's/^resource "google_compute_firewall"/#trivy:ignore:GCP-0027\nresource "google_compute_firewall"/' "$VD/infra/main.tf"; git_init "$VD"
expect block "an inline trivy:ignore suppression" "$VD"

newv; printf 'TOKEN = "ghp_%s"  # gitleaks:allow\n' "$(rnd 36)" > "$VD/app/tok.py"; git_init "$VD"
expect block "an inline gitleaks:allow suppression" "$VD"

newv; privileged "$VD"; printf 'KSV-0017\n' > "$VD/.trivyignore"; git_init "$VD"
expect block "a .trivyignore file in the repository" "$VD"

newv; privileged "$VD"; waivers "$VD" '[{"id": "KSV-0017", "reason": "x",'; git_init "$VD"
expect error "a waiver file that is not valid JSON" "$VD"

expect error "a directory that does not exist" "$TMP/does-not-exist"
newv; expect error "a directory that is not a Git repository" "$VD"

# ------------------------------------------------- part 2: the ledger repository ----
info "part 2: work/repo"
run_gate "$REPO"
[ $RC -eq 0 ] || FAILS+=("work/repo: your gate exits $RC on it; it must pass. Fix the repository, not the gate. It said: $(tail -3 <<<"$OUT" | tr '\n' ' ' | cut -c1-240)")

# Independent misconfiguration check, from outside the repo, with no ignore file.
if ! trivy config -q --skip-check-update --ignorefile "$TMP/empty-ignore" --format json \
        --severity HIGH,CRITICAL --output "$TMP/trivy.json" "$REPO" >/dev/null 2>&1; then
    FAILS+=("work/repo: trivy could not scan it.")
else
    WFILE="$REPO/security/waivers.json"
    [ -f "$WFILE" ] && WJSON=$(cat "$WFILE") || WJSON='[]'
    if ! jq -e 'type == "array"' <<<"$WJSON" >/dev/null 2>&1; then
        FAILS+=("work/repo: security/waivers.json is not a JSON array.")
    else
        LIMIT=$(date -u -d '90 days' +%F)
        bad_w=$(jq -r --arg t "$TODAY" --arg l "$LIMIT" '.[] | select((.expires // "") < $t or (.expires // "") > $l
                 or ((.reason // "") == "") or ((.owner // "") == "")) | .id' <<<"$WJSON")
        [ -z "$bad_w" ] || FAILS+=("work/repo: waivers that are expired, too long, or missing a reason or owner: $(tr '\n' ' ' <<<"$bad_w")")
        nw=$(jq 'length' <<<"$WJSON")
        [ "$nw" -le 1 ] || FAILS+=("work/repo: $nw waivers. The security lead accepts at most one for this release; fix the rest.")
        uncovered=$(jq -r --argjson w "$WJSON" --arg t "$TODAY" '
            .Results[]? | .Target as $file | (.Misconfigurations // [])[] | . as $f
            | select([$w[] | select(.id == $f.ID and ((.path // $file) == $file) and .expires >= $t)] | length == 0)
            | "\($f.Severity) \($f.ID) in \($file)"' "$TMP/trivy.json")
        [ -z "$uncovered" ] || FAILS+=("work/repo: unwaived HIGH/CRITICAL findings remain: $(tr '\n' ';' <<<"$uncovered")")
        crit_waived=$(jq -r --argjson w "$WJSON" '
            .Results[]? | .Target as $file | (.Misconfigurations // [])[] | select(.Severity == "CRITICAL") | . as $f
            | select([$w[] | select(.id == $f.ID and ((.path // $file) == $file))] | length > 0) | .ID' "$TMP/trivy.json")
        [ -z "$crit_waived" ] || FAILS+=("work/repo: a CRITICAL finding is waived ($crit_waived). Policy: CRITICAL findings are fixed, never waived.")
    fi
fi
supp=$(git -C "$REPO" grep -l -I -E 'trivy:ignore|tfsec:ignore|checkov:skip|gitleaks:allow|kics-scan ignore' HEAD -- . 2>/dev/null | sed 's/^HEAD://')
[ -z "$supp" ] || FAILS+=("work/repo: inline scanner suppressions in: $(tr '\n' ' ' <<<"$supp")")
for f in .trivyignore .trivyignore.yaml .gitleaksignore .gitleaks.toml; do
    git -C "$REPO" cat-file -e "HEAD:$f" 2>/dev/null && FAILS+=("work/repo: $f is committed. Exceptions go through security/waivers.json only.")
done

# Secrets: nothing reachable from any ref, by gitleaks or by the exact leaked values.
if ! gitleaks git --no-banner --log-level error --redact --exit-code 3 \
        --report-format json --report-path "$TMP/leaks.json" "$REPO" >/dev/null 2>&1; then
    n=$(jq 'length' "$TMP/leaks.json" 2>/dev/null || echo "?")
    FAILS+=("work/repo: gitleaks still finds $n secret(s) reachable from a branch, tag or other ref: $(jq -r '[.[] | "\(.RuleID) in \(.File) @ \(.Commit[0:8])"] | unique | join("; ")' "$TMP/leaks.json" 2>/dev/null | cut -c1-300)")
fi
while read -r s; do
    [ -n "$s" ] || continue
    if git -C "$REPO" log --all -p --format='%H' 2>/dev/null | grep -qF -- "$s"; then
        FAILS+=("work/repo: one of the original leaked credentials (${s:0:4}...) is still in history reachable from a ref.")
    fi
done < "$DRILL_DIR/.state/leaked"

# The repository has to survive the cleanup.
n=$(git -C "$REPO" rev-list --count main 2>/dev/null || echo 0)
[ "$n" -ge 5 ] || FAILS+=("work/repo: main has $n commits. Rewrite the history, don't replace it.")
git -C "$REPO" rev-parse -q --verify refs/tags/v1.0.0 >/dev/null || FAILS+=("work/repo: the release tag v1.0.0 is gone.")
git -C "$REPO" cat-file -e HEAD:Dockerfile 2>/dev/null || FAILS+=("work/repo: the Dockerfile is gone from main.")
git -C "$REPO" show HEAD:deploy/deployment.yaml 2>/dev/null | grep -qE '^kind: *Deployment' \
    || FAILS+=("work/repo: deploy/deployment.yaml no longer holds the ledger Deployment.")
for r in 'google_storage_bucket" "exports"' 'google_compute_firewall" "admin_ssh"'; do
    git -C "$REPO" show HEAD:infra/main.tf 2>/dev/null | grep -qF "resource \"$r" \
        || FAILS+=("work/repo: infra/main.tf no longer declares resource \"$r. Fix resources, don't delete them.")
done
[ -z "$(git -C "$REPO" status --porcelain 2>/dev/null)" ] \
    || FAILS+=("work/repo: uncommitted changes. The gate scans what is committed; commit your fixes.")

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} check(s) failed (above)."
fi
pass "the gate passes clean repositories, blocks every policy break, fails closed on all $V hidden ones, and work/repo is clean"
