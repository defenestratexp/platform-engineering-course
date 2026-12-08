#!/usr/bin/env bash
# l02 setup: builds work/repo, a Git repository with six commits of history (two of
# which leak credentials), scanner findings in the Dockerfile, the Kubernetes manifests
# and the Terraform, and a waiver file with one expired waiver. Also copies the gate
# script stub to work/gate.sh and checks Trivy can scan offline.
#
# The credentials are random, generated here, and never valid anywhere.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd git
require_cmd jq
require_cmd trivy "Install Trivy 0.60 or later: https://trivy.dev/latest/getting-started/installation/"
require_cmd gitleaks "Install gitleaks 8.x: https://github.com/gitleaks/gitleaks#installing"

W="$DRILL_DIR/work"
if [ -d "$W" ]; then
    echo "work/ already exists. For a fresh start: rm -rf work .state && ./setup.sh" >&2
    exit 1
fi

# Trivy's misconfiguration checks come in a bundle it downloads once and caches. Make
# sure it is there now, so verify.sh never needs the network.
probe=$(mktemp -d)
printf 'FROM scratch\n' > "$probe/Dockerfile"
if ! trivy config -q "$probe" >/dev/null 2>&1; then
    rm -rf "$probe"
    unrunnable "trivy could not load its misconfiguration checks (the first run downloads a bundle; are you offline?). Run 'trivy config .' once with network, then ./setup.sh again."
fi
rm -rf "$probe"

rnd() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$1" || true; }
mkdir -p "$DRILL_DIR/.state"
GCP_KEY="AIza$(rnd 35)"
GH_TOKEN="ghp_$(rnd 36)"
printf '%s\n%s\n' "$GCP_KEY" "$GH_TOKEN" > "$DRILL_DIR/.state/leaked"

mkdir -p "$W"
cp "$DRILL_DIR/starter/gate.sh" "$W/gate.sh"
chmod +x "$W/gate.sh"

R="$W/repo"
git init -q -b main "$R"
cd "$R"
git config user.name "Sam Okoro"
git config user.email "sam.okoro@example.com"
commit() { # commit <days-ago> <message>
    local when; when=$(date -d "$1 days ago 15:00" '+%Y-%m-%dT%H:%M:%S')
    git add -A
    GIT_AUTHOR_DATE="$when" GIT_COMMITTER_DATE="$when" git commit -q -m "$2"
}
S="$DRILL_DIR/starter/repo"

cp "$S/README.md" "$S/Dockerfile" .
mkdir -p app && cp "$S/app/server.py" app/
commit 60 "ledger-api skeleton"

mkdir -p config
cat > config/settings.py <<PY
# Address lookups for the ledger export.
MAPS_API_KEY = "$GCP_KEY"
PY
commit 52 "Add address lookup for exports"

mkdir -p deploy infra
cp "$S/deploy/"*.yaml deploy/
cp "$S/infra/main.tf" infra/
commit 45 "Deploy manifests and export bucket"

cat > config/settings.py <<'PY'
# Address lookups for the ledger export. The key comes from the environment.
import os

MAPS_API_KEY = os.environ.get("MAPS_API_KEY", "")
PY
commit 30 "Remove hardcoded API key"
git tag v1.0.0

mkdir -p scripts
cp "$S/scripts/release.sh" scripts/
printf 'GH_TOKEN=%s\n' "$GH_TOKEN" > .env
commit 12 "Release script"

mkdir -p security
jq -n --arg old "$(date -d '140 days ago' +%F)" --arg soon "$(date -d '60 days' +%F)" '[
  {id: "KSV-0009", path: "deploy/deployment.yaml",
   reason: "ledger needs host networking for the legacy settlement listener (SEC-1180)",
   owner: "team-ledger", expires: $old},
  {id: "GCP-0066", path: "infra/main.tf",
   reason: "CMEK for the export bucket lands with the KMS rollout (PLAT-2207)",
   owner: "platform", expires: $soon}
]' > security/waivers.json
commit 5 "Record scanner waivers"

cd "$DRILL_DIR"
echo
echo "work/repo is the ledger-api repository (branch main, tag v1.0.0)."
echo "work/gate.sh is the gate script stub. Read README.md for the contract."
