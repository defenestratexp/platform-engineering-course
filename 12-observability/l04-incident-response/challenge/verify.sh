#!/usr/bin/env bash
# l04 verify: the incident is over and written up.
#   1. the guardrails and the application code are as setup.sh left them
#   2. both Deployments are fully rolled out and orders serves the NEW release (v2, with
#      tax), priced by a running pricing pod
#   3. for 60 seconds every request succeeds and no container restarts
#   4. work/postmortem.md has the required sections, with real content
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_kube
require_cmd python3
NS=m12-l04
M="$DRILL_DIR/manifests"
W="$DRILL_DIR/work"

kc get namespace "$NS" >/dev/null 2>&1 || fail "namespace $NS does not exist. Run ./setup.sh first."

# 1. guardrails and code unchanged -------------------------------------------------------
max=$(kc -n "$NS" get limitrange guardrails -o jsonpath='{.spec.limits[0].max.memory}' 2>/dev/null)
[ "$max" = 128Mi ] || fail "limitrange guardrails is missing or changed (max memory '$max', want 128Mi). The guardrail stays; fix the workload."
same_cm() { # configmap key file
    local got; got=$(kc -n "$NS" get configmap "$1" -o "go-template={{index .data \"$2\"}}" 2>/dev/null) || return 1
    [ "$got" = "$(cat "$3")" ]
}
same_cm pricing-app pricing.py "$M/pricing.py" || fail "configmap pricing-app was changed. The application code is not the problem; leave it as it was."
same_cm orders-v1 orders.py "$M/orders_v1.py" || fail "configmap orders-v1 was changed. Leave the application code as it was."
same_cm orders-v2 orders.py "$M/orders_v2.py" || fail "configmap orders-v2 was changed. Leave the application code as it was."

# 2. rolled out, and on the new release ------------------------------------------------
for d in pricing orders; do
    kc -n "$NS" get deploy "$d" >/dev/null 2>&1 || fail "deployment $d does not exist."
    kc -n "$NS" rollout status "deploy/$d" --timeout=90s >/dev/null 2>&1 \
        || fail "deployment $d is not fully rolled out and available."
done
cm=$(kc -n "$NS" get deploy orders -o jsonpath='{.spec.template.spec.volumes[?(@.name=="app")].configMap.name}')
get_order() { kc get --raw "/api/v1/namespaces/$NS/services/http:orders:http/proxy/orders?item=$1" 2>/dev/null; }
body=$(get_order widget) || fail "GET /orders through service orders fails: the service is still down."
printf '%s' "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d.get("version")==2 and "tax_cents" in d else 1)' \
    || fail "orders is healthy but serving the old release (no tax). Rolling back stopped the bleeding; the 2026.12.07-1 release still has to ship (orders v2, configmap orders-v2; it is running '$cm'). Fix forward."
pricers=$(kc -n "$NS" get pods -l app=pricing -o jsonpath='{range .items[?(@.status.phase=="Running")]}{.metadata.name}{"\n"}{end}')
by=$(printf '%s' "$body" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("priced_by",""))')
echo "$pricers" | grep -qx "$by" || fail "the order was priced by '$by', which is not a running pricing pod."

# 3. stable for 60 seconds ---------------------------------------------------------------
restarts() {
    kc -n "$NS" get pods -o jsonpath='{range .items[*]}{range .status.containerStatuses[*]}{.restartCount}{"\n"}{end}{end}' \
        | awk '{s += $1} END {print s + 0}'
}
before=$(restarts)
info "watching for 60 seconds: every request must succeed, no container may restart"
end=$(( SECONDS + 60 )); n=0
while [ $SECONDS -lt $end ]; do
    n=$((n + 1))
    body=$(get_order "sku-$n") || fail "request $n of the 60-second window failed: orders is not stable yet."
    printf '%s' "$body" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d.get("version")==2 else 1)' \
        || fail "request $n was answered by an old orders pod: the rollout is not finished."
    sleep 3
done
after=$(restarts)
[ "$after" = "$before" ] || fail "containers in $NS restarted $((after - before)) time(s) during the 60-second window. Something is still crash-looping (look at its last state)."
kc -n "$NS" get pods -o jsonpath='{range .items[*]}{.status.containerStatuses[*].state.waiting.reason}{"\n"}{end}' | grep -q . \
    && fail "a container in $NS is still waiting (for example in CrashLoopBackOff)."

# 4. the postmortem ----------------------------------------------------------------------
[ -f "$W/postmortem.md" ] || fail "work/postmortem.md is missing. Copy it from starter/postmortem.md and fill it in."
python3 - "$W/postmortem.md" <<'PY' || fail "work/postmortem.md is not finished (see above)."
import re, sys

text = open(sys.argv[1], encoding="utf-8").read()
problems = []
if "[fill in" in text:
    problems.append("placeholders are left (search for '[fill in').")
# grade only what was written: drop every placeholder, even one spanning several lines
text = re.sub(r"\[fill in[^\]]*\]", "", text, flags=re.S)

sections, current = {}, None
for line in text.splitlines():
    m = re.match(r"^##\s+(.*?)\s*$", line)
    if m:
        current = re.sub(r"\(required\)", "", m.group(1), flags=re.I).strip().lower()
        sections[current] = []
    elif current is not None:
        sections[current].append(line)

def section(*names):
    for title, lines in sections.items():
        if any(n in title for n in names):
            return lines
    return None

def content(lines):
    """Lines that are not blank, not the template's guidance, not placeholders."""
    out = []
    for l in lines:
        s = l.strip()
        if not s:
            continue
        out.append(s)
    return out

summary = section("summary")
if summary is None or len(" ".join(content(summary))) < 80:
    problems.append("Summary: write two or three sentences (what broke, for whom, how long, how it was fixed).")

impact = section("impact")
if impact is None or not content(impact) or not re.search(r"\d", " ".join(content(impact))):
    problems.append("Impact: quantify it (minutes, percentage of requests, error budget used).")

timeline = section("timeline")
ts = re.compile(r"\b([01]?\d|2[0-3]):[0-5]\d(:[0-5]\d)?\b")
entries = [l for l in content(timeline or []) if re.match(r"^([-*]|\d+\.|\|)", l) and ts.search(l)]
if len(entries) < 5:
    problems.append(f"Timeline: at least 5 entries that start with a time (HH:MM), found {len(entries)}.")

factors = section("contributing")
items = [l for l in content(factors or []) if re.match(r"^([-*]|\d+\.)\s+\S", l) and len(l) >= 25]
if len(items) < 2:
    problems.append(f"Contributing factors: at least 2 list items of real substance, found {len(items)}.")

actions = section("action item")
owned = 0
if actions is not None:
    rows = [l for l in content(actions) if l.startswith("|")]
    header = None
    for r in rows:
        cells = [c.strip() for c in r.strip("|").split("|")]
        if header is None:
            if any(c.lower() == "owner" for c in cells):
                header = [c.lower() for c in cells]
            continue
        if all(set(c) <= set("-: ") for c in cells):
            continue
        i = header.index("owner")
        owner = cells[i] if i < len(cells) else ""
        action = cells[0] if cells else ""
        if len(action) >= 10 and owner and owner.lower() not in {"-", "?", "tbd", "n/a", "none"}:
            owned += 1
    for l in content(actions):
        m = re.match(r"^([-*]|\d+\.)\s+(.*)$", l)
        if m and re.search(r"owner\s*:\s*\S{2,}", m.group(2), re.I):
            owned += 1
if owned < 2:
    problems.append(f"Action items: at least 2 actions, each with an owner, found {owned}.")

if problems:
    for p in problems:
        print("    " + p, file=sys.stderr)
    sys.exit(1)
PY

pass "orders serves the new release, nothing restarted for a minute, and the postmortem is written."
