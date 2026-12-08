#!/usr/bin/env bash
# l03 verify: checks the signed release from the outside.
#
#   - work/app/Dockerfile builds FROM a base image pinned by digest
#   - work/deploy.yaml references one image in localhost:5011/m11/notes by digest, and
#     that digest exists in the registry
#   - admit.sh admits it with work/cosign.pub: signature, CycloneDX SBOM attestation and
#     SLSA provenance attestation all verify on that digest
#   - the SBOM describes the image (CycloneDX, real component list); the provenance names
#     the trusted builder, a build type, a source, and the pinned base image's digest
#   - and the controls work: the same admission check rejects an unsigned image, an image
#     signed with someone else's key, an image referenced by tag, and one from another
#     registry
#
# It never reads how you built, signed or attested; any correct sequence passes.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/tools.sh"
require_docker
require_cmd jq
require_cmd curl
need_cosign

W="$DRILL_DIR/work"
[ -d "$W" ] || fail "work/ does not exist. Run ./setup.sh first."
check_http http://127.0.0.1:5011/v2/ 200 || fail "the registry on localhost:5011 is not running. Run ./setup.sh."
[ -f "$W/cosign.pub" ] || fail "work/cosign.pub does not exist. Generate a key pair in work/."
[ -f "$W/deploy.yaml" ] || fail "work/deploy.yaml does not exist."
[ -f "$W/app/Dockerfile" ] || fail "work/app/Dockerfile does not exist."

TMP="$DRILL_DIR/.verify-tmp"
rm -rf "$TMP"; mkdir -p "$TMP"
cleanup() {
    docker image rm -f localhost:5011/m11/notes:verify-unsigned localhost:5011/m11/notes:verify-forged >/dev/null 2>&1
    rm -rf "$TMP"
}
trap cleanup EXIT
FAILS=()

# ---- the base image is pinned by digest ----------------------------------------------
from=$(grep -iE '^[[:space:]]*FROM[[:space:]]' "$W/app/Dockerfile" | head -1 | awk '{print $2}')
if [[ $from =~ @sha256:([0-9a-f]{64})$ ]]; then
    BASE_DIGEST=${BASH_REMATCH[1]}
else
    BASE_DIGEST=""
    FAILS+=("work/app/Dockerfile: the base image '$from' is not pinned by digest (name:tag@sha256:...).")
fi

# ---- the manifest references one image by digest, and it exists ------------------------
mapfile -t imgs < <(sed -nE 's/^[[:space:]-]*image:[[:space:]]*["'\'']?([^"'\'' ]+)["'\'']?[[:space:]]*$/\1/p' "$W/deploy.yaml")
[ ${#imgs[@]} -eq 1 ] || fail "work/deploy.yaml must have exactly one container image; found ${#imgs[@]}."
IMG=${imgs[0]}
[[ $IMG =~ ^localhost:5011/m11/notes@sha256:([0-9a-f]{64})$ ]] \
    || fail "work/deploy.yaml: image is '$IMG'; it must be localhost:5011/m11/notes@sha256:<digest>."
DIGEST=sha256:${BASH_REMATCH[1]}
ACCEPT='application/vnd.oci.image.index.v1+json,application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.list.v2+json,application/vnd.docker.distribution.manifest.v2+json'
code=$(curl -s -o /dev/null -w '%{http_code}' -I -H "Accept: $ACCEPT" "http://127.0.0.1:5011/v2/m11/notes/manifests/$DIGEST")
[ "$code" = 200 ] || fail "the digest in work/deploy.yaml ($DIGEST) is not in the registry (HTTP $code). Push the image, then use the digest the registry reports."

# ---- the provided admission check admits it ------------------------------------------
out=$("$DRILL_DIR/admit.sh" "$W/deploy.yaml" "$W/cosign.pub" 2>&1); rc=$?
case $rc in
    0) ;;
    1) FAILS+=("admit.sh denied work/deploy.yaml: $(grep DENY <<<"$out" | head -1)") ;;
    *) unrunnable "admit.sh could not run: $out" ;;
esac

# ---- what the attestations say ---------------------------------------------------------
payload() { # <type> -> decoded in-toto statement(s), one per line
    "$COSIGN" verify-attestation --key "$W/cosign.pub" --insecure-ignore-tlog=true --type "$1" "$IMG" 2>/dev/null \
        | jq -c '.payload | @base64d | fromjson' 2>/dev/null
}
sbom=$(payload cyclonedx | tail -1)
if [ -n "$sbom" ]; then
    jq -e '.predicate.bomFormat == "CycloneDX"' <<<"$sbom" >/dev/null \
        || FAILS+=("the SBOM attestation's predicate is not a CycloneDX document (bomFormat).")
    n=$(jq '[.predicate.components[]?] | length' <<<"$sbom")
    [ "$n" -ge 5 ] || FAILS+=("the SBOM lists $n components; an SBOM of this image lists the base image's packages too. Generate it from the image, not by hand.")
    jq -e --arg d "${DIGEST#sha256:}" '[.subject[]?.digest.sha256] | index($d) != null' <<<"$sbom" >/dev/null \
        || FAILS+=("the SBOM attestation's subject is not the image digest in deploy.yaml.")
fi
prov=$(payload slsaprovenance1 | tail -1)
if [ -n "$prov" ]; then
    jq -e '.predicateType == "https://slsa.dev/provenance/v1"' <<<"$prov" >/dev/null \
        || FAILS+=("the provenance attestation is not SLSA provenance v1.")
    jq -e '(.predicate.buildDefinition.buildType // "") | test("^[a-z][a-z0-9+.-]*://")' <<<"$prov" >/dev/null \
        || FAILS+=("provenance: buildDefinition.buildType must be a URI.")
    jq -e '(.predicate.buildDefinition.externalParameters.source // "") | (length > 0 and (test("REPLACE") | not))' <<<"$prov" >/dev/null \
        || FAILS+=("provenance: buildDefinition.externalParameters.source must say where the source came from.")
    if [ -n "$BASE_DIGEST" ]; then
        jq -e --arg d "$BASE_DIGEST" '[.predicate.buildDefinition.resolvedDependencies[]? | select(.digest.sha256 == $d)] | length > 0' <<<"$prov" >/dev/null \
            || FAILS+=("provenance: resolvedDependencies doesn't record the base image digest your Dockerfile pins (sha256:${BASE_DIGEST:0:12}...).")
    fi
fi

# ---- the controls reject what they should ----------------------------------------------
probe_deny() { # <description> <manifest> <pubkey>
    local o r
    o=$("$DRILL_DIR/admit.sh" "$2" "$3" 2>&1); r=$?
    [ $r -eq 1 ] || FAILS+=("$1 was not denied by admit.sh (exit $r): $(tail -1 <<<"$o")")
}
manifest_for() { sed -E "s#^([[:space:]-]*image:[[:space:]]*).*#\1$1#" "$W/deploy.yaml" > "$2"; }

mkdir -p "$TMP/ctx"
printf 'not the release\n' > "$TMP/ctx/payload.txt"
printf 'FROM scratch\nCOPY payload.txt /payload.txt\n' > "$TMP/ctx/Dockerfile"
if docker build -q -t localhost:5011/m11/notes:verify-unsigned "$TMP/ctx" >/dev/null 2>&1 \
   && docker push -q localhost:5011/m11/notes:verify-unsigned >/dev/null 2>&1; then
    U=$(curl -s -I -H "Accept: $ACCEPT" http://127.0.0.1:5011/v2/m11/notes/manifests/verify-unsigned \
        | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}')
    manifest_for "localhost:5011/m11/notes@$U" "$TMP/unsigned.yaml"
    probe_deny "an unsigned image" "$TMP/unsigned.yaml" "$W/cosign.pub"

    # Same image, signed and attested by an attacker's key that copies your builder ID.
    printf 'FROM scratch\nCOPY payload.txt /forged.txt\n' > "$TMP/ctx/Dockerfile"
    docker build -q -t localhost:5011/m11/notes:verify-forged "$TMP/ctx" >/dev/null 2>&1
    docker push -q localhost:5011/m11/notes:verify-forged >/dev/null 2>&1
    F=$(curl -s -I -H "Accept: $ACCEPT" http://127.0.0.1:5011/v2/m11/notes/manifests/verify-forged \
        | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}')
    printf '{"mediaType":"application/vnd.dev.sigstore.signingconfig.v0.2+json","rekorTlogConfig":{},"tsaConfig":{}}' > "$TMP/sc.json"
    ( cd "$TMP" && COSIGN_PASSWORD=x "$COSIGN" generate-key-pair --output-key-prefix attacker >/dev/null 2>&1 )
    printf '{"bomFormat":"CycloneDX","specVersion":"1.6","components":[]}' > "$TMP/sbom.json"
    jq '.runDetails.builder.id = "https://ci.example.com/builders/m11-l03"' "$DRILL_DIR/starter/provenance.json" > "$TMP/prov.json"
    for step in "sign" "attest --type cyclonedx --predicate $TMP/sbom.json" "attest --type slsaprovenance1 --predicate $TMP/prov.json"; do
        # shellcheck disable=SC2086
        COSIGN_PASSWORD=x "$COSIGN" $step --key "$TMP/attacker.key" --signing-config "$TMP/sc.json" -y \
            "localhost:5011/m11/notes@$F" >/dev/null 2>&1
    done
    manifest_for "localhost:5011/m11/notes@$F" "$TMP/forged.yaml"
    "$DRILL_DIR/admit.sh" "$TMP/forged.yaml" "$TMP/attacker.pub" >/dev/null 2>&1 \
        || unrunnable "verify could not build its forged-image test case (cosign signing failed)."
    probe_deny "an image signed with a different key" "$TMP/forged.yaml" "$W/cosign.pub"
else
    unrunnable "verify could not build and push its test images to localhost:5011."
fi
manifest_for "localhost:5011/m11/notes:verify-unsigned" "$TMP/bytag.yaml"
probe_deny "an image referenced by tag" "$TMP/bytag.yaml" "$W/cosign.pub"
manifest_for "registry.example.com/m11/notes@$DIGEST" "$TMP/elsewhere.yaml"
probe_deny "an image from an untrusted registry" "$TMP/elsewhere.yaml" "$W/cosign.pub"

if [ ${#FAILS[@]} -gt 0 ]; then
    printf '  - %s\n' "${FAILS[@]}" >&2
    fail "${#FAILS[@]} check(s) failed (above)."
fi
pass "the release is pinned, signed, attested (SBOM and provenance) and admitted; unsigned, forged, by-tag and foreign images are denied"
