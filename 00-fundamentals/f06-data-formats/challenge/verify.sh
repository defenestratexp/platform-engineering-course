#!/usr/bin/env bash
# f06 verify: runs answers.sh against the fixture data AND a held-out data set,
# normalises each answer, and compares it with the expected answer. The expected
# answers were computed independently of jq and yq; only their SHA-256 digests
# are stored here, so reading this file will not tell you the answers.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"

require_cmd jq
require_cmd yq "Install mikefarah yq v4: https://github.com/mikefarah/yq"
yq --version 2>&1 | grep -q 'mikefarah' \
    || unrunnable "this 'yq' is not mikefarah yq v4 (the Python 'yq' wrapper has a different syntax)."
require_cmd sha256sum

ANSWERS="$DRILL_DIR/answers.sh"
[ -f "$ANSWERS" ] || fail "answers.sh is missing."

export LC_ALL=C   # byte-order sorting, the same order jq's sort uses

# dataset:question:kind:sha256 of the normalised expected answer
EXPECTED='
main:q1:text:b725094004ad808799dbce4ca943af231d86fb5729399d7ca75bb4bdaf0cf97c
main:q2:text:1a252402972f6057fa53cc172b52b9ffca698e18311facd0f3b06ecaaef79e17
main:q3:text:a1651386c206b10c0fca64b103b8496a50ddb2af607680f38e087f65fe320585
main:q4:json:d425bce8052ae73079329ab33a26ebfc0ba7ebbd8ceb9da19ce520e3271dc8df
main:q5:text:d692cf78581e96553ccd58c28920765df62540c4ee3c20b130e471a24c001122
main:q6:json:24cf862c7afd416d5fa5a4355d7336785047e9a988e3368190c7e62d42ec3da1
main:q7:text:53c234e5e8472b6ac51c1ae1cab3fe06fad053beb8ebfd8977b010655bfdd3c3
main:q8:text:d994185155f0e3228ffb20ce3697a23a54d96eb9e51eaf8f57eeb924d714827c
main:q9:json:2946b2f1c664185ba320a5d595cd7b1886a03c58067b1d8fd1bdb806f749f042
holdout:q1:text:fe4d846bbc686b713445640d400074fffb29cc16fce23b82d725f3a467f5e321
holdout:q2:text:7ee29791fc17e986b97128845622b077fb45e349fdb80523fac9dba879b4ad60
holdout:q3:text:5debb3020eb15ebdbaec8c26c2ac6768b16cc0061781290f595115aaf8730927
holdout:q4:json:f91b95939b64995f1410ed04ab49f1ce5d5b0b83ac86ee05c2abfa940a8ba173
holdout:q5:text:2ff0f505799a137510ab80df2f9f711f5eecaf8bbfac0299c40d537aa5b4ebeb
holdout:q6:json:358596f117ca1845a0b6395c3d5411a3f36c4802d390f43c23777a35925e00cb
holdout:q7:text:7de1555df0c2700329e815b93b32c571c3ea54dc967b89e81ab73b9972b72d1d
holdout:q8:text:e49c81e2d2f84e259d40e2fb8192f3bcd198b355184845d76d8f58807d0d78ee
holdout:q9:json:f30f7e6683066178f1cd1c04583a9cef4afc62f32e511a15477d8822654b444f
'

# Text answers: strip trailing whitespace on each line and trailing blank lines.
norm_text() {
    awk '{ sub(/[ \t\r]+$/, ""); line[NR] = $0 }
         END { n = NR; while (n > 0 && line[n] == "") n--; for (i = 1; i <= n; i++) print line[i] }'
}
# JSON answers: any formatting is fine; compare compact with sorted keys.
norm_json() { jq -cS . 2>/dev/null; }

wrong=()
for entry in $EXPECTED; do
    IFS=: read -r set q kind want <<<"$entry"
    if [ "$set" = main ]; then
        pods="$DRILL_DIR/fixtures/pods.json"; values="$DRILL_DIR/fixtures/values.yaml"
    else
        pods="$DRILL_DIR/fixtures/holdout/pods.json"; values="$DRILL_DIR/fixtures/holdout/values.yaml"
    fi
    out=$(PODS="$pods" VALUES="$values" timeout 20 bash "$ANSWERS" "$q" 2>/dev/null)
    rc=$?
    if [ $rc -eq 3 ]; then wrong+=("$q($set: not answered)"); continue; fi
    if [ $rc -ne 0 ]; then wrong+=("$q($set: exited $rc)"); continue; fi
    if [ "$kind" = json ]; then
        normd=$(printf '%s\n' "$out" | norm_json) || { wrong+=("$q($set: not valid JSON)"); continue; }
        [ -n "$normd" ] || { wrong+=("$q($set: not valid JSON)"); continue; }
    else
        normd=$(printf '%s\n' "$out" | norm_text)
    fi
    got=$(printf '%s\n' "$normd" | sha256sum | cut -d' ' -f1)
    [ "$got" = "$want" ] || wrong+=("$q($set)")
done

if [ ${#wrong[@]} -gt 0 ]; then
    info "wrong or missing answers: ${wrong[*]}"
    info "'main' is fixtures/; 'holdout' is fixtures/holdout/. Run: PODS=fixtures/holdout/pods.json VALUES=fixtures/holdout/values.yaml ./answers.sh qN"
    fail "${#wrong[@]} of 18 checks did not match."
fi
pass "all nine filters give the right answer on both data sets"
