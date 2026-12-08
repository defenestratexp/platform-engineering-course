#!/usr/bin/env bash
# admit.sh <manifest.yaml> <public-key>: a small stand-in for an admission controller
# that verifies images (Binary Authorization, Sigstore policy-controller, Kyverno
# verifyImages). For every container image in the manifest it requires:
#
#   1. the image comes from the trusted registry localhost:5011
#   2. it is referenced by digest (@sha256:...), not by tag
#   3. a signature on that digest verifies against the public key
#   4. a CycloneDX SBOM attestation on that digest verifies against the key
#   5. a SLSA provenance v1 attestation on that digest verifies against the key and
#      names the trusted builder https://ci.example.com/builders/m11-l03
#
# Exit 0: ADMIT. Exit 1: DENY, with the reason. Exit 2: could not run.
# Signatures are checked offline: key-based, no transparency log (see the lesson for why
# a production policy would also require the log).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/tools.sh"
need_cosign
command -v jq >/dev/null 2>&1 || { echo "NOT RUNNABLE: jq is not installed" >&2; exit 2; }

MANIFEST=${1:-}; KEY=${2:-}
[ -f "$MANIFEST" ] || { echo "usage: admit.sh <manifest.yaml> <public-key>" >&2; exit 2; }
[ -f "$KEY" ] || { echo "admit.sh: public key '$KEY' not found" >&2; exit 2; }
TRUSTED_REGISTRY=localhost:5011/
TRUSTED_BUILDER=https://ci.example.com/builders/m11-l03

deny() { echo "DENY  $1: $2"; exit 1; }

images=$(sed -nE 's/^[[:space:]-]*image:[[:space:]]*["'\'']?([^"'\'' ]+)["'\'']?[[:space:]]*$/\1/p' "$MANIFEST")
[ -n "$images" ] || deny "$MANIFEST" "no container images found"

for img in $images; do
    case $img in "$TRUSTED_REGISTRY"*) ;; *) deny "$img" "not from the trusted registry $TRUSTED_REGISTRY" ;; esac
    [[ $img =~ @sha256:[0-9a-f]{64}$ ]] || deny "$img" "not pinned by digest; a tag can be moved to other content"
    "$COSIGN" verify --key "$KEY" --insecure-ignore-tlog=true "$img" >/dev/null 2>&1 \
        || deny "$img" "no signature that verifies against $KEY"
    "$COSIGN" verify-attestation --key "$KEY" --insecure-ignore-tlog=true --type cyclonedx "$img" >/dev/null 2>&1 \
        || deny "$img" "no CycloneDX SBOM attestation that verifies against $KEY"
    prov=$("$COSIGN" verify-attestation --key "$KEY" --insecure-ignore-tlog=true --type slsaprovenance1 "$img" 2>/dev/null) \
        || deny "$img" "no SLSA provenance v1 attestation that verifies against $KEY"
    builders=$(jq -r '.payload | @base64d | fromjson | .predicate.runDetails.builder.id // empty' <<<"$prov" 2>/dev/null)
    grep -qxF "$TRUSTED_BUILDER" <<<"$builders" \
        || deny "$img" "provenance does not name the trusted builder $TRUSTED_BUILDER"
    echo "ADMIT $img"
done
exit 0
