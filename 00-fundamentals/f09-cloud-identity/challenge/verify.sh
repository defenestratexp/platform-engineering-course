#!/usr/bin/env bash
# f09 verify: grades answers.txt against the expected decision for every
# scenario. Only salted SHA-256 digests of the expected answers are stored, and
# only per-cloud counts of wrong answers are reported: reason it out, don't
# search for it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd sha256sum

ANSWERS="$DRILL_DIR/answers.txt"
[ -f "$ANSWERS" ] || fail "answers.txt is missing."

EXPECTED='
A01 ccc66a8ccf09eb8e22e88d7a3c28655c7130f7e31902e14c9ae334720a3a16bb
A02 40c1172c91c8912ce937c536c4bbf01dd09fe7ddde460121305ffe67fa6c5375
A03 803968ea3b67310e9681b1b664b1688f61df34529857dd3a439dde20211bce8d
A04 1a2873526d98546d6f6ebb78786cfa10e596597426122c06b614c7ff6d13cc17
A05 a8bcfa7b176e5a09617658930ba1fb88ab2e63f0ebc96a08b418c7663c887afd
A06 364d6b881bc9163c34c93027450eadb5de49b1f98b7326b6f06ca604cc8bfe24
A07 c2b44221a8e8cd5a20e0a6a67b29f2f564f3893d7e9a1616f1e836876893de69
A08 eb83ab94afd8de4efe5292f9636afc1fef6c6b005d33be23e2f55e596d75c58f
A09 f57815a336f2380a361bc6d9a25a52d0b332a703005b09aa29cd14db95fbb731
A10 600cbffd9138830161fda80f84d85b500d2c97e3be61668523ecde34917b6f77
A11 b8e5056d9a15d499625bd03d8b2018ab0425470d81cffb10f678a0f79d248bec
A12 a4e48c311dc48d87c0d36251ded7ace0c770bf21be0ebc5ddd6eeb4cd65ba9ec
A13 afe0b0bea8ae0cfaa06294530200e5c2d8d56644f322b3415ab5e89a8c19111e
A14 572827e83af38bece83cd3eaa987e587f7212992b7cc56fca9ef8976f771ea88
A15 873346f0f8c052ecf06c032f5660d39582d33676d5d68cb0bd3a700302c00787
A16 5de220d5316c77103aaa46c7abb6c4488f79457ff0204a461d6ca6c80d1d20b2
G01 738d87fcd611871d57e20943da53031448fcc8f9862ed8d90fb95aed732a6a50
G02 2e2058342270b965d6e8aab72c4cdc8522fce65a7465c7f5dc909e737ca8e880
G03 3c837062674c41f9512e605eb234868ae261475fec7273a9dca60459962ec0b6
G04 5d4972efe75a0195b572a6814d0f8cdc1499e42d93781d8aa2eacdb1614caf85
G05 33fe4c07aa3c596ab46c5c862915a41b5d3e4adb0f16449766ae5646095046b5
G06 f93f00ce5ce7f079670ab5f55669951f06e14df1497dd1e47de800be3844845c
G07 89a7b6c2d21ca341e8f196962b2c4fc66093405c8c175f749310af2e6a22606f
G08 b104c15d5fb4370e814be97769309f1845d3c60aecf4d7f9dee935da95ea3c50
G09 679e4236488c0afa71dc674d75b06bbbd33d7e48d9837729dd2373e68b55d96d
G10 77b94c585b91580410901c17c57792d22aa5bb2a62b4eb16cac7e9f18834405c
G11 ebfe10e00181e1997fcdb771c442af7ff57da67418fae43447c97fde01d1c671
G12 04b534ff0071a861aab523bfdf907a2904b3079f784016f1e60f2e58230812ef
G13 837f70f2f9575bc7511e6e94e65f0324f3e9231cb0f307f889e70e22f34fe79e
G14 53b5bb09a71738a73541d75a8dad2627c7c3fc1c760dcebec49194a443373be9
'
AWS_CODES=" ALLOW EXPLICIT_DENY SCP_IMPLICIT_DENY IMPLICIT_DENY BOUNDARY_IMPLICIT_DENY CANNOT_ASSUME "
GCP_CODES=" ALLOW DENY_POLICY NO_BINDING CANNOT_IMPERSONATE "

declare -A given=()
while read -r id code extra; do
    case "$id" in ''|\#*) continue ;; esac
    [ -z "${extra:-}" ] || fail "line for $id has more than one code: '$code $extra'."
    [ -z "${given[$id]+x}" ] || fail "$id is answered more than once."
    given[$id]=${code:-}
done < "$ANSWERS"

aws_wrong=0; gcp_wrong=0; missing=(); invalid=()
while read -r id digest; do
    [ -n "$id" ] || continue
    code=${given[$id]:-}
    if [ -z "$code" ]; then missing+=("$id"); continue; fi
    case "$id" in
        A*) [[ "$AWS_CODES" == *" $code "* ]] || { invalid+=("$id:$code"); continue; } ;;
        G*) [[ "$GCP_CODES" == *" $code "* ]] || { invalid+=("$id:$code"); continue; } ;;
    esac
    got=$(printf 'f09:%s:%s' "$id" "$code" | sha256sum | cut -d' ' -f1)
    if [ "$got" != "$digest" ]; then
        case "$id" in A*) aws_wrong=$((aws_wrong + 1)) ;; G*) gcp_wrong=$((gcp_wrong + 1)) ;; esac
    fi
done <<<"$EXPECTED"

[ ${#missing[@]} -eq 0 ] || fail "no answer yet for: ${missing[*]}"
[ ${#invalid[@]} -eq 0 ] || fail "not a valid code for that cloud: ${invalid[*]}"
if [ $((aws_wrong + gcp_wrong)) -gt 0 ]; then
    info "AWS scenarios wrong: $aws_wrong of 16"
    info "GCP scenarios wrong: $gcp_wrong of 14"
    fail "$((aws_wrong + gcp_wrong)) answer(s) are wrong. Re-walk the evaluation order for each one."
fi
pass "all 30 access decisions are correct"
