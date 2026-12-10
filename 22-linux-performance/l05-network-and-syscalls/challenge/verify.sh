#!/usr/bin/env bash
# l05 verify: quotes answers 60 requests from the host with p99 <= 50 ms and no errors;
# legacy-pricing (another team's) is still running and listening; and during the run no
# connection attempt is dropped at a full listen queue in the box (TcpExtListenOverflows
# does not move), so quotes is not still knocking on a backend that can't answer.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_docker
require_cmd python3
NAME=m22-l05
URL="http://127.0.0.1:18522/quote"

[ "$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = true ] \
    || fail "container $NAME is not running. Run ./setup.sh first."
docker exec "$NAME" pgrep -x legacy-pricing >/dev/null \
    || fail "legacy-pricing is not running. It belongs to another team: don't stop it (./teardown.sh && ./setup.sh to start over)."
docker exec "$NAME" ss -Hltn 'sport = :9001' | grep -q LISTEN \
    || fail "nothing listens on 127.0.0.1:9001 in the box any more. legacy-pricing is not yours to change."

overflows() { docker exec "$NAME" nstat -az TcpExtListenOverflows | awk '$1=="TcpExtListenOverflows" {print $2}'; }
o0=$(overflows)
out=$(python3 - "$URL" <<'PY'
import json, sys, time, urllib.request
url = sys.argv[1]
lat, errs = [], []
for i in range(60):
    t = time.monotonic()
    try:
        with urllib.request.urlopen(f"{url}?sku={1000 + i}", timeout=5) as r:
            body = json.loads(r.read())
            assert "price" in body
        lat.append((time.monotonic() - t) * 1000)
    except Exception as e:
        errs.append(str(e))
lat.sort()
p = lambda q: round(lat[min(len(lat) - 1, int(q * len(lat)))], 1) if lat else None
print(json.dumps({"ok": len(lat), "errors": len(errs), "p50": p(0.5), "p99": p(0.99), "first_error": errs[0] if errs else None}))
PY
)
o1=$(overflows)
info "result: $out"
errs=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["errors"])' "$out")
p99=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["p99"] or 99999)' "$out")
[ "$errs" -eq 0 ] || fail "$errs of 60 requests failed ($(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["first_error"])' "$out"))."
awk -v p="$p99" 'BEGIN{exit !(p <= 50)}' || fail "p99 is ${p99} ms; the target is 50 ms."
[ $(( o1 - o0 )) -eq 0 ] \
    || fail "$(( o1 - o0 )) connection attempts were dropped at a full listen queue during the run. quotes is still trying a backend that can't accept; a shorter timeout only hides that."
pass "quotes p99 ${p99} ms, no errors, and nothing is knocking on a dead backend."
