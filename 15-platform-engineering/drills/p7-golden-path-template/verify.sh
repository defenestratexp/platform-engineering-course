#!/usr/bin/env bash
# Objective pass/fail for p7-golden-path-template. Runs YOUR generator,
# $TEMPLATE_DIR/new-service, into scratch directories and checks what comes out: it builds,
# tests, serves, and carries the platform's pins. Checks the product, not the template.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/../lib/sdk.sh"
require_go; require_cmd curl; require_cmd python3; require_cmd make
GEN="$TEMPLATE_DIR/new-service"
[ -x "$GEN" ] || unrunnable "no executable $GEN (export TEMPLATE_DIR)."
TPL=$(scratch_copy "$TEMPLATE_DIR" template)
GEN="$TPL/new-service"
cd "$SDK_TMP" || exit 2

tv=$("$GEN" --version 2>/dev/null); [[ $tv =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "'new-service --version' printed '$tv', want X.Y.Z."
info "ok: template version $tv"

# bad input: refuse and create nothing
for bad in "Bad_Name" "-x" "a" "ledger service"; do
    "$GEN" "$bad" team-x "$SDK_TMP/bad" </dev/null >/dev/null 2>&1 && fail "new-service accepted the name '$bad' (names: ^[a-z][a-z0-9-]{1,30}\$)."
    [ -e "$SDK_TMP/bad" ] && fail "new-service '$bad' failed but left $SDK_TMP/bad behind."
done
mkdir -p "$SDK_TMP/taken"; echo keep >"$SDK_TMP/taken/notes.txt"
"$GEN" ledger team-x "$SDK_TMP/taken" </dev/null >/dev/null 2>&1 && fail "new-service wrote into a non-empty directory."
[ "$(cat "$SDK_TMP/taken/notes.txt")" = keep ] && [ "$(ls -A "$SDK_TMP/taken" | wc -l)" -eq 1 ] || fail "new-service changed a non-empty target directory."
info "ok: bad names and non-empty targets refused"

check_service() { # <name> <owner> <port>
    local n=$1 o=$2 port=$3 d="$SDK_TMP/svc-$1"
    step "new-service $n $o" "$GEN" "$n" "$o" "$d"
    for f in go.mod Makefile Dockerfile Jenkinsfile catalog-info.yaml .devcontainer/devcontainer.json README.md .template-version; do
        [ -f "$d/$f" ] || fail "$n: no $f in the generated service."
    done
    grep -qx "module go.example.com/$n" "$d/go.mod" || fail "$n: go.mod should say 'module go.example.com/$n'."
    grep -qE '^go 1\.[0-9]+(\.[0-9]+)?$' "$d/go.mod" || fail "$n: go.mod needs a go line."
    [ "$(cat "$d/.template-version")" = "$tv" ] || fail "$n: .template-version should hold '$tv' (the template that made it)."
    if grep -rIl --exclude-dir=.git -e '{{' -e '}}' "$d" | grep -q .; then fail "$n: template placeholders left in: $(grep -rIl -e '{{' -e '}}' "$d" | head -3 | tr '\n' ' ')"; fi
    # pins
    grep -E '^FROM ' "$d/Dockerfile" | awk '{print $2}' | while read -r img; do
        [[ $img == *@sha256:* ]] && continue
        [[ ${img##*/} == *:* && ${img##*:} != latest ]] || { echo "$img"; exit 1; }
    done >"$SDK_TMP/froms" || fail "$n: Dockerfile FROM not pinned: $(cat "$SDK_TMP/froms")"
    grep -qE "@Library\('jenkins-shared-lib@v[0-9]+(\.[0-9]+){0,2}'\)" "$d/Jenkinsfile" || fail "$n: Jenkinsfile must load jenkins-shared-lib at a pinned version (p5)."
    grep -q 'notifyJenkinsBuild' "$d/Jenkinsfile" || fail "$n: Jenkinsfile should report status with notifyJenkinsBuild."
    python3 - "$d/.devcontainer/devcontainer.json" <<'PY' || fail "$n: .devcontainer/devcontainer.json must be plain JSON with a pinned 'image' (tag or digest, not latest)."
import json, sys
c = json.load(open(sys.argv[1]))
img = c.get("image", "")
last = img.rsplit("/", 1)[-1]
assert "@sha256:" in img or (":" in last and not last.endswith(":latest")), img
PY
    python3 - "$d/catalog-info.yaml" "$n" "$o" <<'PY' || fail "$n: catalog-info.yaml (Backstage descriptor) is wrong."
import re, sys
t, n, o = open(sys.argv[1]).read(), sys.argv[2], sys.argv[3]
def want(pat, what):
    if not re.search(pat, t, re.M):
        sys.exit(print(f"  catalog-info.yaml: {what}", file=sys.stderr) or 1)
want(r"^apiVersion:\s*backstage\.io/v1alpha1\s*$", "apiVersion: backstage.io/v1alpha1")
want(r"^kind:\s*Component\s*$", "kind: Component")
want(rf"^metadata:\s*\n(?:\s+.*\n)*?\s+name:\s*{re.escape(n)}\s*$", f"metadata.name: {n}")
want(rf"^spec:\s*\n(?:\s+.*\n)*?\s+owner:\s*{re.escape(o)}\s*$", f"spec.owner: {o}")
want(r"^spec:\s*\n(?:\s+.*\n)*?\s+type:\s*service\s*$", "spec.type: service")
want(r"^spec:\s*\n(?:\s+.*\n)*?\s+lifecycle:\s*experimental\s*$", "spec.lifecycle: experimental")
PY
    # it works
    step "$n: make test"  make -C "$d" test
    step "$n: make build" make -C "$d" build
    [ -x "$d/bin/$n" ] || fail "$n: make build should produce bin/$n."
    PORT=$port "$d/bin/$n" >"$SDK_TMP/$n.log" 2>&1 & local pid=$!
    wait_for 10 curl -fsS "http://127.0.0.1:$port/healthz" || { kill $pid; cat "$SDK_TMP/$n.log" >&2; fail "$n: GET /healthz on PORT=$port never returned 2xx."; }
    local v; v=$(curl -fsS "http://127.0.0.1:$port/version"); kill $pid; wait $pid 2>/dev/null
    python3 -c 'import json,sys; v=json.loads(sys.argv[1]); assert v["name"]==sys.argv[2] and isinstance(v["version"],str) and v["version"], v' "$v" "$n" \
        || fail "$n: GET /version should return JSON with name '$n' and a non-empty version, got: $v"
    info "ok: $n builds, tests, serves /healthz and /version, and carries the pins"
}
check_service ledger team-payments 18471
check_service search-api team-search 18472
grep -rqs ledger "$SDK_TMP/svc-search-api" && fail "search-api contains 'ledger': something in the template is hard-coded."
pass "two services from one template: named, owned, pinned, catalogued, and working on day one."
