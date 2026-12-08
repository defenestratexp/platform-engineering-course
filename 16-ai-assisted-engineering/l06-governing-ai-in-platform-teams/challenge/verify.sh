#!/usr/bin/env bash
# Grades the governance report in work/. Everything runs offline, on a temporary copy:
#   1. work/ must build as a main package (go build), gofmt -l must list nothing, and
#      go vet must be clean
#   2. hidden checks, written below as a Go test, run the binary on two hidden datasets
#      (a small one that exercises every classification and attribution rule, and a
#      generated one with empty cohorts) and on the starter's data, and compare every
#      number with the contract, within a small tolerance; then the usage errors
#   3. work/recommendation.json is checked against the true numbers for the starter's
#      data: required fields, decisions consistent with the evidence, evidence values
#      that match, the policy violations, and outcome measures rather than vanity ones
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd go "Install Go 1.25 or newer: https://go.dev/dl/"
require_cmd gofmt

W="$DRILL_DIR/work"
[ -f "$W/go.mod" ] || fail "work/ has no go.mod. Run ./setup.sh to copy the starter module."
export GOTOOLCHAIN=local GOPROXY=off

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" "$T/check" "$T/data/tiny" "$T/data/gen" "$T/data/starter"
cp -R "$W/." "$T/src/"
cp "$DRILL_DIR/starter/data/"*.json "$T/data/starter/"
show() { sed 's/^/    /' "$1" | head -n "${2:-30}" >&2; }

info "go build, gofmt, go vet"
( cd "$T/src" && go build -o "$T/govreport" . ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "work/ does not build (it must be a main package at the module root)."; }
unformatted=$(cd "$T/src" && gofmt -l . 2>&1)
[ -z "$unformatted" ] || fail "these files are not gofmt-formatted: $(echo "$unformatted" | tr '\n' ' ')(run gofmt -w)"
( cd "$T/src" && go vet ./... ) >"$T/.out" 2>&1 || { show "$T/.out"; fail "go vet reports problems."; }

# ------------------------------------------------------------ hidden datasets ----
cat > "$T/data/tiny/prs.json" <<'JSON_EOF'
[
  {"id": 1, "team": "web", "author": "dev-1", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-10-01T00:00:00Z", "approved": "2026-10-01T04:00:00Z", "merged": "2026-10-01T05:00:00Z", "paths": ["svc/web/a.go"], "lines_changed": 40, "ai_cost_usd": 2.0, "reverts": 0},
  {"id": 2, "team": "web", "author": "dev-2", "labels": [], "trailers": ["Assisted-By: coding-agent"], "opened": "2026-10-01T00:00:00Z", "approved": "2026-10-01T10:00:00Z", "merged": "2026-10-01T11:00:00Z", "paths": ["svc/web/b.go"], "lines_changed": 12, "ai_cost_usd": 0, "reverts": 0},
  {"id": 3, "team": "web", "author": "dev-3", "labels": [], "trailers": ["Signed-off-by: dev-3"], "opened": "2026-10-02T00:00:00Z", "approved": "2026-10-02T01:00:00Z", "merged": "2026-10-02T02:00:00Z", "paths": ["svc/web/a.go"], "lines_changed": 5, "ai_cost_usd": 0, "reverts": 0},
  {"id": 4, "team": "pay", "author": "dev-4", "labels": [], "trailers": [], "opened": "2026-10-02T00:00:00Z", "approved": "2026-10-02T06:00:00Z", "merged": "2026-10-02T07:00:00Z", "paths": ["svc/web/c.go", "svc/pay/x.go"], "lines_changed": 300, "ai_cost_usd": 1.0, "reverts": 0},
  {"id": 5, "team": "pay", "author": "dev-5", "labels": [], "trailers": [], "opened": "2026-10-03T00:00:00Z", "approved": "2026-10-03T02:00:00Z", "merged": "2026-10-03T03:00:00Z", "paths": ["svc/pay/y.go"], "lines_changed": 80, "ai_cost_usd": 0, "reverts": 0},
  {"id": 6, "team": "id", "author": "dev-6", "labels": ["AI-Assisted"], "trailers": [], "opened": "2026-10-03T00:00:00Z", "approved": null, "merged": null, "paths": ["lib/crypto/k.go"], "lines_changed": 200, "ai_cost_usd": 4.0, "reverts": 0},
  {"id": 7, "team": "platform", "author": "deps-bot[bot]", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-10-03T00:00:00Z", "approved": "2026-10-03T00:10:00Z", "merged": "2026-10-03T00:20:00Z", "paths": ["lib/crypto/go.mod"], "lines_changed": 2, "ai_cost_usd": 5.0, "reverts": 0},
  {"id": 8, "team": "web", "author": "dev-1", "labels": ["fix"], "trailers": [], "opened": "2026-10-08T00:00:00Z", "approved": "2026-10-08T03:00:00Z", "merged": "2026-10-08T04:00:00Z", "paths": ["svc/web/a.go"], "lines_changed": 3, "ai_cost_usd": 0, "reverts": 0},
  {"id": 9, "team": "web", "author": "dev-2", "labels": [], "trailers": [], "opened": "2026-11-20T00:00:00Z", "approved": "2026-11-20T01:00:00Z", "merged": "2026-11-20T02:00:00Z", "paths": ["svc/web/b.go"], "lines_changed": 12, "ai_cost_usd": 0, "reverts": 2},
  {"id": 10, "team": "pay", "author": "dev-3", "labels": ["fix"], "trailers": [], "opened": "2026-10-25T00:00:00Z", "approved": "2026-10-25T01:00:00Z", "merged": "2026-10-25T02:00:00Z", "paths": ["svc/pay/x.go"], "lines_changed": 4, "ai_cost_usd": 0, "reverts": 0},
  {"id": 11, "team": "web", "author": "dev-4", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-10-04T00:00:00Z", "approved": null, "merged": "2026-10-04T01:00:00Z", "paths": ["svc/web/d.go"], "lines_changed": 20, "ai_cost_usd": 1.5, "reverts": 0},
  {"id": 12, "team": "id", "author": "dev-9", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-10-05T00:00:00Z", "approved": "2026-10-05T08:00:00Z", "merged": "2026-10-05T09:00:00Z", "paths": ["lib/crypto/m.go"], "lines_changed": 150, "ai_cost_usd": 3.0, "reverts": 0}
]
JSON_EOF
cat > "$T/data/tiny/deploys.json" <<'JSON_EOF'
[
  {"id": "d1", "service": "web", "at": "2026-10-01T12:00:00Z", "prs": [1, 2], "rollback_of": ""},
  {"id": "d2", "service": "web", "at": "2026-10-02T12:00:00Z", "prs": [3, 4], "rollback_of": ""},
  {"id": "d3", "service": "pay", "at": "2026-10-03T12:00:00Z", "prs": [5], "rollback_of": ""},
  {"id": "d4", "service": "pay", "at": "2026-10-03T13:00:00Z", "prs": [], "rollback_of": "d3"},
  {"id": "d5", "service": "id", "at": "2026-10-05T12:00:00Z", "prs": [11, 12], "rollback_of": ""},
  {"id": "d6", "service": "web", "at": "2026-10-09T00:00:00Z", "prs": [8, 1], "rollback_of": ""},
  {"id": "d8", "service": "platform", "at": "2026-10-03T01:00:00Z", "prs": [7], "rollback_of": ""},
  {"id": "d7", "service": "web", "at": "2026-10-01T06:00:00Z", "prs": [1], "rollback_of": ""}
]
JSON_EOF
cat > "$T/data/tiny/incidents.json" <<'JSON_EOF'
[
  {"id": "inc-1", "severity": "sev2", "caused_by_deploy": "d1", "caused_by_pr": 0},
  {"id": "inc-2", "severity": "sev2", "caused_by_deploy": "d2", "caused_by_pr": 4},
  {"id": "inc-3", "severity": "sev4", "caused_by_deploy": "d5", "caused_by_pr": 0},
  {"id": "inc-4", "severity": "sev1", "caused_by_deploy": "d6", "caused_by_pr": 8}
]
JSON_EOF
cat > "$T/data/tiny/risk-tiers.json" <<'JSON_EOF'
{"supervised": ["svc/pay/"], "prohibited": ["lib/crypto/"]}
JSON_EOF
cat > "$T/data/gen/prs.json" <<'JSON_EOF'
[
  {"id": 138, "team": "search", "author": "dev-99", "labels": ["fix"], "trailers": [], "opened": "2026-09-22T08:16:15Z", "approved": "2026-09-22T13:09:32Z", "merged": "2026-09-22T16:37:19Z", "paths": ["services/search/ui/f111.go"], "lines_changed": 312, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 128, "team": "identity", "author": "dev-31", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-15T09:00:00Z", "approved": null, "merged": null, "paths": ["libs/crypto/f128.go"], "lines_changed": 707, "ai_cost_usd": 3.33, "reverts": 0},
  {"id": 133, "team": "platform", "author": "deps-bot[bot]", "labels": [], "trailers": ["Signed-off-by: deps-bot[bot]"], "opened": "2026-09-09T09:00:00Z", "approved": "2026-09-09T13:09:32Z", "merged": "2026-09-09T15:59:32Z", "paths": ["go.mod", "go.sum"], "lines_changed": 716, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 107, "team": "catalog", "author": "dev-03", "labels": [], "trailers": [], "opened": "2026-09-04T04:49:47Z", "approved": "2026-09-04T11:40:23Z", "merged": "2026-09-04T14:12:20Z", "paths": ["services/catalog/api/f107.go"], "lines_changed": 593, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 123, "team": "catalog", "author": "dev-22", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-11T12:03:22Z", "approved": "2026-09-11T17:04:49Z", "merged": "2026-09-11T19:58:01Z", "paths": ["services/catalog/ui/f123.go"], "lines_changed": 8, "ai_cost_usd": 4.45, "reverts": 0},
  {"id": 134, "team": "checkout", "author": "dev-24", "labels": [], "trailers": [], "opened": "2026-09-16T00:36:20Z", "approved": "2026-09-16T08:43:40Z", "merged": "2026-09-16T14:27:06Z", "paths": ["services/checkout/api/f104.go", "services/checkout/README.md"], "lines_changed": 629, "ai_cost_usd": 0.0, "reverts": 104},
  {"id": 116, "team": "identity", "author": "dev-20", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-08T08:51:57Z", "approved": "2026-09-08T10:23:05Z", "merged": "2026-09-08T11:38:11Z", "paths": ["services/identity/worker/f116.go", "services/identity/README.md"], "lines_changed": 71, "ai_cost_usd": 0.8, "reverts": 0},
  {"id": 130, "team": "search", "author": "dev-40", "labels": [], "trailers": ["assisted-by: review-agent"], "opened": "2026-09-04T09:00:00Z", "approved": null, "merged": null, "paths": ["services/search/api/f130.go"], "lines_changed": 258, "ai_cost_usd": 4.16, "reverts": 0},
  {"id": 139, "team": "identity", "author": "dev-99", "labels": ["fix"], "trailers": [], "opened": "2026-09-28T19:10:00Z", "approved": "2026-09-29T04:55:47Z", "merged": "2026-09-29T05:31:58Z", "paths": ["services/identity/ui/f125.go"], "lines_changed": 427, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 114, "team": "catalog", "author": "dev-17", "labels": [], "trailers": [], "opened": "2026-09-07T08:08:37Z", "approved": "2026-09-07T14:27:43Z", "merged": "2026-09-07T18:51:59Z", "paths": ["services/catalog/worker/f114.go"], "lines_changed": 742, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 140, "team": "payments", "author": "dev-99", "labels": ["fix"], "trailers": ["Signed-off-by: dev-99"], "opened": "2026-09-20T04:57:59Z", "approved": "2026-09-20T09:29:13Z", "merged": "2026-09-20T12:38:54Z", "paths": ["services/catalog/api/f106.go"], "lines_changed": 219, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 113, "team": "search", "author": "dev-18", "labels": [], "trailers": [], "opened": "2026-09-06T21:03:54Z", "approved": "2026-09-07T03:44:59Z", "merged": "2026-09-07T04:20:09Z", "paths": ["services/search/api/f113.go"], "lines_changed": 671, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 117, "team": "catalog", "author": "dev-01", "labels": [], "trailers": [], "opened": "2026-09-08T17:08:57Z", "approved": "2026-09-09T01:24:25Z", "merged": "2026-09-09T03:37:47Z", "paths": ["services/catalog/api/f117.go"], "lines_changed": 241, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 127, "team": "identity", "author": "dev-30", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-06T09:00:00Z", "approved": "2026-09-06T11:58:05Z", "merged": "2026-09-06T16:02:56Z", "paths": ["libs/crypto/f127.go"], "lines_changed": 103, "ai_cost_usd": 1.66, "reverts": 0},
  {"id": 120, "team": "checkout", "author": "dev-02", "labels": [], "trailers": [], "opened": "2026-09-10T06:22:27Z", "approved": "2026-09-10T08:48:41Z", "merged": "2026-09-10T12:30:56Z", "paths": ["services/checkout/ui/f120.go"], "lines_changed": 508, "ai_cost_usd": 8.79, "reverts": 0},
  {"id": 118, "team": "search", "author": "dev-08", "labels": ["ai-assisted"], "trailers": ["Signed-off-by: dev-08"], "opened": "2026-09-09T06:15:26Z", "approved": "2026-09-09T11:30:00Z", "merged": "2026-09-09T14:24:42Z", "paths": ["services/identity/authz/f118.go"], "lines_changed": 539, "ai_cost_usd": 0.85, "reverts": 0},
  {"id": 112, "team": "payments", "author": "dev-16", "labels": [], "trailers": [], "opened": "2026-09-06T10:50:43Z", "approved": "2026-09-06T19:10:29Z", "merged": "2026-09-06T23:57:16Z", "paths": ["services/catalog/api/f112.go", "services/payments/README.md"], "lines_changed": 884, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 122, "team": "search", "author": "dev-12", "labels": [], "trailers": ["Assisted-by: coding-agent", "Signed-off-by: dev-12"], "opened": "2026-09-11T02:43:09Z", "approved": "2026-09-12T12:19:49Z", "merged": "2026-09-12T16:25:03Z", "paths": ["db/migrations/f122.go"], "lines_changed": 399, "ai_cost_usd": 8.52, "reverts": 0},
  {"id": 126, "team": "search", "author": "dev-22", "labels": [], "trailers": [], "opened": "2026-09-12T23:59:51Z", "approved": "2026-09-13T02:02:43Z", "merged": "2026-09-13T05:01:20Z", "paths": ["services/search/worker/f126.go"], "lines_changed": 242, "ai_cost_usd": 2.8, "reverts": 0},
  {"id": 121, "team": "identity", "author": "dev-10", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-10T15:49:01Z", "approved": "2026-09-10T18:23:06Z", "merged": "2026-09-10T19:07:03Z", "paths": ["services/identity/ui/f121.go"], "lines_changed": 330, "ai_cost_usd": 5.65, "reverts": 0},
  {"id": 104, "team": "checkout", "author": "dev-19", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-02T19:11:01Z", "approved": "2026-09-03T01:19:57Z", "merged": "2026-09-03T04:51:20Z", "paths": ["services/checkout/api/f104.go", "services/checkout/README.md"], "lines_changed": 555, "ai_cost_usd": 7.73, "reverts": 0},
  {"id": 109, "team": "identity", "author": "dev-08", "labels": [], "trailers": [], "opened": "2026-09-05T04:54:12Z", "approved": "2026-09-05T10:08:34Z", "merged": "2026-09-05T15:19:49Z", "paths": ["services/identity/api/f109.go"], "lines_changed": 383, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 103, "team": "search", "author": "dev-03", "labels": [], "trailers": ["Assisted-by: coding-agent"], "opened": "2026-09-02T08:01:29Z", "approved": "2026-09-02T09:38:49Z", "merged": "2026-09-02T12:41:56Z", "paths": ["services/search/api/f103.go", "services/search/README.md"], "lines_changed": 29, "ai_cost_usd": 3.81, "reverts": 0},
  {"id": 132, "team": "platform", "author": "deps-bot[bot]", "labels": [], "trailers": [], "opened": "2026-09-03T09:00:00Z", "approved": "2026-09-03T12:44:30Z", "merged": "2026-09-03T14:51:26Z", "paths": ["go.mod", "go.sum"], "lines_changed": 410, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 135, "team": "payments", "author": "dev-23", "labels": [], "trailers": [], "opened": "2026-09-25T15:52:02Z", "approved": "2026-09-25T21:50:59Z", "merged": "2026-09-26T01:00:15Z", "paths": ["db/migrations/f110.go"], "lines_changed": 725, "ai_cost_usd": 0.0, "reverts": 110},
  {"id": 124, "team": "catalog", "author": "dev-08", "labels": ["ai-assisted"], "trailers": ["Signed-off-by: dev-08"], "opened": "2026-09-11T23:25:23Z", "approved": "2026-09-12T10:38:52Z", "merged": "2026-09-12T15:25:43Z", "paths": ["services/payments/ledger/f124.go"], "lines_changed": 418, "ai_cost_usd": 8.32, "reverts": 0},
  {"id": 115, "team": "checkout", "author": "dev-16", "labels": [], "trailers": [], "opened": "2026-09-07T19:41:14Z", "approved": "2026-09-08T00:15:52Z", "merged": "2026-09-08T05:14:19Z", "paths": ["services/checkout/api/f115.go"], "lines_changed": 752, "ai_cost_usd": 6.66, "reverts": 0},
  {"id": 102, "team": "search", "author": "dev-04", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-01T22:06:46Z", "approved": "2026-09-02T03:30:47Z", "merged": "2026-09-02T04:18:09Z", "paths": ["services/payments/ledger/f102.go"], "lines_changed": 303, "ai_cost_usd": 7.9, "reverts": 0},
  {"id": 125, "team": "identity", "author": "dev-05", "labels": [], "trailers": [], "opened": "2026-09-12T12:14:45Z", "approved": "2026-09-12T16:44:01Z", "merged": "2026-09-12T19:10:00Z", "paths": ["services/identity/ui/f125.go"], "lines_changed": 191, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 110, "team": "payments", "author": "dev-09", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-05T12:41:44Z", "approved": "2026-09-05T18:00:36Z", "merged": "2026-09-05T21:45:25Z", "paths": ["db/migrations/f110.go"], "lines_changed": 822, "ai_cost_usd": 8.48, "reverts": 0},
  {"id": 129, "team": "identity", "author": "dev-32", "labels": [], "trailers": [], "opened": "2026-09-24T09:00:00Z", "approved": "2026-09-24T23:26:12Z", "merged": "2026-09-24T23:59:24Z", "paths": ["libs/crypto/f129.go"], "lines_changed": 832, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 131, "team": "search", "author": "dev-41", "labels": [], "trailers": ["Assisted-by: coding-agent", "Signed-off-by: dev-41"], "opened": "2026-09-11T09:00:00Z", "approved": null, "merged": null, "paths": ["services/search/worker/f131.go"], "lines_changed": 210, "ai_cost_usd": 6.94, "reverts": 0},
  {"id": 101, "team": "payments", "author": "dev-22", "labels": ["ai-assisted"], "trailers": [], "opened": "2026-09-01T11:18:54Z", "approved": "2026-09-01T15:06:44Z", "merged": "2026-09-01T20:48:01Z", "paths": ["services/catalog/api/f101.go"], "lines_changed": 747, "ai_cost_usd": 4.72, "reverts": 0},
  {"id": 119, "team": "checkout", "author": "dev-09", "labels": [], "trailers": ["Assisted-by: coding-agent", "Signed-off-by: dev-09"], "opened": "2026-09-09T16:00:12Z", "approved": "2026-09-09T20:49:25Z", "merged": "2026-09-10T01:57:48Z", "paths": ["services/identity/authz/f119.go", "services/checkout/README.md"], "lines_changed": 624, "ai_cost_usd": 0.53, "reverts": 0},
  {"id": 136, "team": "identity", "author": "dev-19", "labels": ["fix"], "trailers": ["Assisted-by: coding-agent"], "opened": "2026-09-14T12:58:05Z", "approved": "2026-09-14T14:41:23Z", "merged": "2026-09-14T20:01:02Z", "paths": ["libs/crypto/f127.go"], "lines_changed": 791, "ai_cost_usd": 2.77, "reverts": 0},
  {"id": 106, "team": "payments", "author": "dev-02", "labels": [], "trailers": ["Signed-off-by: dev-02"], "opened": "2026-09-03T16:44:47Z", "approved": "2026-09-04T01:50:17Z", "merged": "2026-09-04T04:57:59Z", "paths": ["services/catalog/api/f106.go"], "lines_changed": 758, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 105, "team": "identity", "author": "dev-07", "labels": [], "trailers": ["Assisted-by: coding-agent", "Signed-off-by: dev-07"], "opened": "2026-09-03T09:36:16Z", "approved": "2026-09-03T14:16:15Z", "merged": "2026-09-03T18:26:00Z", "paths": ["services/identity/authz/f105.go"], "lines_changed": 877, "ai_cost_usd": 6.43, "reverts": 0},
  {"id": 137, "team": "payments", "author": "dev-99", "labels": ["fix"], "trailers": ["Signed-off-by: dev-99"], "opened": "2026-09-22T23:57:16Z", "approved": "2026-09-23T04:24:36Z", "merged": "2026-09-23T09:43:19Z", "paths": ["services/catalog/api/f112.go"], "lines_changed": 338, "ai_cost_usd": 0.0, "reverts": 0},
  {"id": 108, "team": "identity", "author": "dev-14", "labels": ["ai-assisted"], "trailers": ["Signed-off-by: dev-14"], "opened": "2026-09-04T17:43:42Z", "approved": "2026-09-04T19:46:30Z", "merged": "2026-09-04T20:17:42Z", "paths": ["services/identity/api/f108.go"], "lines_changed": 395, "ai_cost_usd": 2.31, "reverts": 0},
  {"id": 111, "team": "search", "author": "dev-03", "labels": [], "trailers": ["assisted-by: review-agent", "Signed-off-by: dev-03"], "opened": "2026-09-06T00:46:21Z", "approved": "2026-09-06T04:39:33Z", "merged": "2026-09-06T08:16:15Z", "paths": ["services/search/ui/f111.go", "services/search/README.md"], "lines_changed": 827, "ai_cost_usd": 6.39, "reverts": 0}
]
JSON_EOF
cat > "$T/data/gen/deploys.json" <<'JSON_EOF'
[
  {"id": "d-001", "service": "checkout", "at": "2026-09-03T23:22:47Z", "prs": [104], "rollback_of": ""},
  {"id": "d-002", "service": "checkout", "at": "2026-09-08T23:27:30Z", "prs": [115], "rollback_of": ""},
  {"id": "d-003", "service": "identity", "at": "2026-09-06T17:36:45Z", "prs": [127], "rollback_of": ""},
  {"id": "d-004", "service": "identity", "at": "2026-09-06T18:36:45Z", "prs": [], "rollback_of": "d-003"},
  {"id": "d-005", "service": "search", "at": "2026-09-02T23:38:23Z", "prs": [102, 103], "rollback_of": ""},
  {"id": "d-006", "service": "identity", "at": "2026-09-04T09:39:03Z", "prs": [105], "rollback_of": ""},
  {"id": "d-007", "service": "payments", "at": "2026-09-04T15:42:03Z", "prs": [106], "rollback_of": ""},
  {"id": "d-008", "service": "catalog", "at": "2026-09-05T05:52:27Z", "prs": [107], "rollback_of": ""},
  {"id": "d-009", "service": "identity", "at": "2026-09-05T18:17:32Z", "prs": [108, 109], "rollback_of": ""},
  {"id": "d-010", "service": "payments", "at": "2026-09-06T03:35:48Z", "prs": [110], "rollback_of": ""},
  {"id": "d-011", "service": "search", "at": "2026-09-06T17:08:56Z", "prs": [111], "rollback_of": ""},
  {"id": "d-012", "service": "payments", "at": "2026-09-07T11:35:09Z", "prs": [112], "rollback_of": ""},
  {"id": "d-013", "service": "search", "at": "2026-09-07T23:48:45Z", "prs": [113], "rollback_of": ""},
  {"id": "d-014", "service": "catalog", "at": "2026-09-08T12:38:34Z", "prs": [114], "rollback_of": ""},
  {"id": "d-015", "service": "catalog", "at": "2026-09-09T14:17:09Z", "prs": [117], "rollback_of": ""},
  {"id": "d-016", "service": "search", "at": "2026-09-10T08:27:19Z", "prs": [118], "rollback_of": ""},
  {"id": "d-017", "service": "checkout", "at": "2026-09-10T18:58:51Z", "prs": [119, 120], "rollback_of": ""},
  {"id": "d-018", "service": "identity", "at": "2026-09-10T22:05:26Z", "prs": [121], "rollback_of": ""},
  {"id": "d-019", "service": "search", "at": "2026-09-12T21:39:01Z", "prs": [122], "rollback_of": ""},
  {"id": "d-020", "service": "catalog", "at": "2026-09-12T15:05:05Z", "prs": [123], "rollback_of": ""},
  {"id": "d-021", "service": "catalog", "at": "2026-09-13T04:44:30Z", "prs": [124], "rollback_of": ""},
  {"id": "d-022", "service": "identity", "at": "2026-09-12T20:31:48Z", "prs": [125], "rollback_of": ""},
  {"id": "d-023", "service": "search", "at": "2026-09-14T00:31:12Z", "prs": [126], "rollback_of": ""},
  {"id": "d-024", "service": "identity", "at": "2026-09-25T04:48:26Z", "prs": [129], "rollback_of": ""},
  {"id": "d-025", "service": "platform", "at": "2026-09-03T16:51:26Z", "prs": [132], "rollback_of": ""},
  {"id": "d-026", "service": "platform", "at": "2026-09-09T17:59:32Z", "prs": [133], "rollback_of": ""},
  {"id": "d-027", "service": "platform", "at": "2026-09-09T18:59:32Z", "prs": [], "rollback_of": "d-026"}
]
JSON_EOF
cat > "$T/data/gen/incidents.json" <<'JSON_EOF'
[
  {"id": "inc-001", "severity": "sev2", "caused_by_deploy": "d-001", "caused_by_pr": 0},
  {"id": "inc-002", "severity": "sev2", "caused_by_deploy": "d-002", "caused_by_pr": 0},
  {"id": "inc-003", "severity": "sev4", "caused_by_deploy": "d-011", "caused_by_pr": 0}
]
JSON_EOF
cat > "$T/data/gen/risk-tiers.json" <<'JSON_EOF'
{
  "supervised": [
    "services/payments/",
    "db/migrations/",
    "services/identity/authz/"
  ],
  "prohibited": [
    "libs/crypto/",
    "services/identity/tokens/"
  ]
}
JSON_EOF

printf 'module govcheck\n\ngo 1.25\n' > "$T/check/go.mod"
cat > "$T/check/check_test.go" <<'GO'
package govcheck

// Hidden checks for the l06 challenge: run the report on datasets whose numbers are
// known, then check the recommendation against the starter data's true numbers.

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

type cohort struct {
	PRs               *int     `json:"prs"`
	Deployed          *int     `json:"deployed"`
	Failed            *int     `json:"failed"`
	ChangeFailureRate *float64 `json:"change_failure_rate"`
	ReviewHoursMedian *float64 `json:"review_hours_median"`
	Reworked          *int     `json:"reworked"`
	ReworkRate        *float64 `json:"rework_rate"`
}

type report struct {
	Segments                map[string]map[string]cohort `json:"segments"`
	ProhibitedAIPRs         []int                        `json:"prohibited_ai_prs"`
	AICostPerAcceptedChange *float64                     `json:"ai_cost_per_accepted_change"`
	Excluded                map[string]int               `json:"excluded"`
}

var expected = map[string]string{
	"tiny":    `{"segments":{"all":{"ai":{"prs":5,"deployed":5,"failed":2,"change_failure_rate":0.4,"review_hours_median":7,"reworked":2,"rework_rate":0.4},"human":{"prs":5,"deployed":3,"failed":2,"change_failure_rate":0.6666666666666666,"review_hours_median":1,"reworked":1,"rework_rate":0.2}},"tier:free":{"ai":{"prs":3,"deployed":3,"failed":1,"change_failure_rate":0.3333333333333333,"review_hours_median":7,"reworked":2,"rework_rate":0.6666666666666666},"human":{"prs":3,"deployed":2,"failed":1,"change_failure_rate":0.5,"review_hours_median":1,"reworked":1,"rework_rate":0.3333333333333333}},"tier:prohibited":{"ai":{"prs":1,"deployed":1,"failed":0,"change_failure_rate":0,"review_hours_median":8,"reworked":0,"rework_rate":0},"human":{"prs":0,"deployed":0,"failed":0,"change_failure_rate":null,"review_hours_median":null,"reworked":0,"rework_rate":null}},"tier:supervised":{"ai":{"prs":1,"deployed":1,"failed":1,"change_failure_rate":1,"review_hours_median":6,"reworked":0,"rework_rate":0},"human":{"prs":2,"deployed":1,"failed":1,"change_failure_rate":1,"review_hours_median":1.5,"reworked":0,"rework_rate":0}}},"prohibited_ai_prs":[6,12],"ai_cost_per_accepted_change":5.75,"excluded":{"bot":1,"unmerged":1}}`,
	"gen":     `{"segments":{"all":{"ai":{"prs":20,"deployed":17,"failed":3,"change_failure_rate":0.17647058823529413,"review_hours_median":4.231944444444444,"reworked":3,"rework_rate":0.15},"human":{"prs":15,"deployed":9,"failed":0,"change_failure_rate":0,"review_hours_median":6.684722222222222,"reworked":0,"rework_rate":0}},"tier:free":{"ai":{"prs":11,"deployed":9,"failed":2,"change_failure_rate":0.2222222222222222,"review_hours_median":2.5680555555555555,"reworked":1,"rework_rate":0.09090909090909091},"human":{"prs":12,"deployed":7,"failed":0,"change_failure_rate":0,"review_hours_median":6.501527777777778,"reworked":0,"rework_rate":0}},"tier:prohibited":{"ai":{"prs":2,"deployed":1,"failed":1,"change_failure_rate":1,"review_hours_median":2.3448611111111113,"reworked":1,"rework_rate":0.5},"human":{"prs":1,"deployed":1,"failed":0,"change_failure_rate":0,"review_hours_median":14.436666666666667,"reworked":0,"rework_rate":0}},"tier:supervised":{"ai":{"prs":7,"deployed":7,"failed":0,"change_failure_rate":0,"review_hours_median":5.314444444444445,"reworked":1,"rework_rate":0.14285714285714285},"human":{"prs":2,"deployed":1,"failed":0,"change_failure_rate":0,"review_hours_median":7.155972222222222,"reworked":0,"rework_rate":0}}},"prohibited_ai_prs":[127,128,136],"ai_cost_per_accepted_change":8.76923076923077,"excluded":{"bot":2,"unmerged":3}}`,
	"starter": `{"segments":{"all":{"ai":{"prs":65,"deployed":56,"failed":17,"change_failure_rate":0.30357142857142855,"review_hours_median":7.1475,"reworked":7,"rework_rate":0.1076923076923077},"human":{"prs":74,"deployed":54,"failed":6,"change_failure_rate":0.1111111111111111,"review_hours_median":4.855277777777777,"reworked":4,"rework_rate":0.05405405405405406}},"tier:free":{"ai":{"prs":31,"deployed":27,"failed":3,"change_failure_rate":0.1111111111111111,"review_hours_median":5.615,"reworked":1,"rework_rate":0.03225806451612903},"human":{"prs":46,"deployed":35,"failed":3,"change_failure_rate":0.08571428571428572,"review_hours_median":3.9779166666666663,"reworked":2,"rework_rate":0.043478260869565216}},"tier:prohibited":{"ai":{"prs":2,"deployed":2,"failed":1,"change_failure_rate":0.5,"review_hours_median":12.150416666666667,"reworked":0,"rework_rate":0},"human":{"prs":3,"deployed":2,"failed":0,"change_failure_rate":0,"review_hours_median":9.204166666666667,"reworked":1,"rework_rate":0.3333333333333333}},"tier:supervised":{"ai":{"prs":32,"deployed":27,"failed":13,"change_failure_rate":0.48148148148148145,"review_hours_median":10.211666666666666,"reworked":6,"rework_rate":0.1875},"human":{"prs":25,"deployed":17,"failed":3,"change_failure_rate":0.17647058823529413,"review_hours_median":6.564166666666667,"reworked":1,"rework_rate":0.04}}},"prohibited_ai_prs":[221,222,224],"ai_cost_per_accepted_change":9.007777777777779,"excluded":{"bot":8,"unmerged":7}}`,
}

var segments = []string{"all", "tier:free", "tier:supervised", "tier:prohibited"}

func run(t *testing.T, args ...string) (string, string, int) {
	t.Helper()
	cmd := exec.Command(os.Getenv("GOVREPORT_BIN"), args...)
	var out, errb bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &errb
	if err := cmd.Start(); err != nil {
		t.Fatalf("starting govreport: %v", err)
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		code := 0
		var ee *exec.ExitError
		if errors.As(err, &ee) {
			code = ee.ExitCode()
		} else if err != nil {
			t.Fatalf("govreport %v: %v", args, err)
		}
		return out.String(), errb.String(), code
	case <-time.After(20 * time.Second):
		cmd.Process.Kill()
		t.Fatalf("govreport %v did not finish within 20 seconds", args)
	}
	return "", "", -1
}

func trunc(s string) string {
	if len(s) > 600 {
		return s[:600] + "..."
	}
	return s
}

func fstr(f *float64) string {
	if f == nil {
		return "null"
	}
	return fmt.Sprintf("%.4f", *f)
}

func istr(i *int) string {
	if i == nil {
		return "missing"
	}
	return fmt.Sprint(*i)
}

func sameF(got, want *float64, tol float64) bool {
	if got == nil || want == nil {
		return got == nil && want == nil
	}
	return math.Abs(*got-*want) <= tol
}

func sameI(got, want *int) bool { return got != nil && want != nil && *got == *want }

func mustReport(t *testing.T, s string) report {
	t.Helper()
	var r report
	dec := json.NewDecoder(strings.NewReader(s))
	if err := dec.Decode(&r); err != nil {
		t.Fatalf("stdout is not one JSON object: %v\n%s", err, trunc(s))
	}
	if dec.More() {
		t.Fatalf("stdout has more than one JSON value: %s", trunc(s))
	}
	return r
}

func TestVerifyReports(t *testing.T) {
	for _, name := range []string{"tiny", "gen", "starter"} {
		t.Run(name, func(t *testing.T) {
			dir := filepath.Join(os.Getenv("DATA_ROOT"), name)
			out, stderr, code := run(t, "-data", dir)
			if code != 0 {
				t.Fatalf("govreport -data <%s dataset> exited %d; want 0\nstderr: %s", name, code, trunc(stderr))
			}
			got, want := mustReport(t, out), mustReport(t, expected[name])
			for _, s := range segments {
				for _, c := range []string{"ai", "human"} {
					g, ok := got.Segments[s][c]
					if !ok {
						t.Errorf("segments[%q][%q] is missing", s, c)
						continue
					}
					w := want.Segments[s][c]
					where := s + " " + c
					for _, f := range []struct {
						field     string
						got, want *int
					}{{"prs", g.PRs, w.PRs}, {"deployed", g.Deployed, w.Deployed}, {"failed", g.Failed, w.Failed}, {"reworked", g.Reworked, w.Reworked}} {
						if !sameI(f.got, f.want) {
							t.Errorf("%s: %s = %s; want %s", where, f.field, istr(f.got), istr(f.want))
						}
					}
					if !sameF(g.ChangeFailureRate, w.ChangeFailureRate, 0.001) {
						t.Errorf("%s: change_failure_rate = %s; want %s", where, fstr(g.ChangeFailureRate), fstr(w.ChangeFailureRate))
					}
					if !sameF(g.ReworkRate, w.ReworkRate, 0.001) {
						t.Errorf("%s: rework_rate = %s; want %s", where, fstr(g.ReworkRate), fstr(w.ReworkRate))
					}
					if !sameF(g.ReviewHoursMedian, w.ReviewHoursMedian, 0.01) {
						t.Errorf("%s: review_hours_median = %s; want %s", where, fstr(g.ReviewHoursMedian), fstr(w.ReviewHoursMedian))
					}
				}
			}
			gp := append([]int(nil), got.ProhibitedAIPRs...)
			slices.Sort(gp)
			if !slices.Equal(gp, want.ProhibitedAIPRs) {
				t.Errorf("prohibited_ai_prs = %v; want %v", got.ProhibitedAIPRs, want.ProhibitedAIPRs)
			}
			if !sameF(got.AICostPerAcceptedChange, want.AICostPerAcceptedChange, 0.01) {
				t.Errorf("ai_cost_per_accepted_change = %s; want %s", fstr(got.AICostPerAcceptedChange), fstr(want.AICostPerAcceptedChange))
			}
			for _, k := range []string{"bot", "unmerged"} {
				if got.Excluded[k] != want.Excluded[k] {
					t.Errorf("excluded[%q] = %d; want %d", k, got.Excluded[k], want.Excluded[k])
				}
			}
		})
	}
}

func TestVerifyUsageErrors(t *testing.T) {
	partial := t.TempDir()
	os.WriteFile(filepath.Join(partial, "prs.json"), []byte("[]"), 0o644)
	broken := t.TempDir()
	src := filepath.Join(os.Getenv("DATA_ROOT"), "tiny")
	for _, f := range []string{"prs.json", "deploys.json", "incidents.json", "risk-tiers.json"} {
		b, _ := os.ReadFile(filepath.Join(src, f))
		if f == "deploys.json" {
			b = []byte(`[{"id": "d1", "prs": [1,`)
		}
		os.WriteFile(filepath.Join(broken, f), b, 0o644)
	}
	for _, args := range [][]string{{}, {"-data", partial}, {"-data", broken}} {
		out, _, code := run(t, args...)
		if code != 2 {
			t.Errorf("govreport %v exited %d; want 2 (missing flag, missing file or invalid JSON). stdout: %s", args, code, trunc(out))
		}
	}
}

type evidence struct {
	Segment string   `json:"segment"`
	Cohort  string   `json:"cohort"`
	Metric  string   `json:"metric"`
	Value   *float64 `json:"value"`
}

type recommendation struct {
	Decisions    map[string]string `json:"decisions"`
	Evidence     []evidence        `json:"evidence"`
	Violations   []int             `json:"violations"`
	ReviewPolicy string            `json:"review_policy"`
	Measures     []string          `json:"measures"`
	CostControl  string            `json:"cost_control"`
	DataBoundary string            `json:"data_boundary"`
	RevisitAfter string            `json:"revisit_after"`
}

func TestVerifyRecommendation(t *testing.T) {
	b, err := os.ReadFile(os.Getenv("RECO"))
	if err != nil {
		t.Fatalf("work/recommendation.json: %v", err)
	}
	var probe map[string]json.RawMessage
	if err := json.Unmarshal(b, &probe); err != nil {
		t.Fatalf("work/recommendation.json is not a JSON object: %v", err)
	}
	for _, k := range []string{"decisions", "evidence", "violations", "review_policy", "measures", "cost_control", "data_boundary", "revisit_after"} {
		if _, ok := probe[k]; !ok {
			t.Errorf("recommendation: the %q field is missing", k)
		}
	}
	var r recommendation
	if err := json.Unmarshal(b, &r); err != nil {
		t.Fatalf("work/recommendation.json has a field of the wrong type: %v", err)
	}
	truth := mustReport(t, expected["starter"])

	allowed := map[string][]string{
		"tier:free":       {"continue", "expand"},
		"tier:supervised": {"restrict", "prohibit"},
		"tier:prohibited": {"prohibit"},
	}
	valid := []string{"expand", "continue", "restrict", "prohibit"}
	if len(r.Decisions) != 3 {
		t.Errorf("recommendation: decisions has %d entries; want exactly tier:free, tier:supervised and tier:prohibited", len(r.Decisions))
	}
	for tier, ok := range allowed {
		d, present := r.Decisions[tier]
		switch {
		case !present:
			t.Errorf("recommendation: no decision for %s", tier)
		case !slices.Contains(valid, d):
			t.Errorf("recommendation: decision %q for %s; want one of %v", d, tier, valid)
		case !slices.Contains(ok, d):
			t.Errorf("recommendation: decision %q for %s is not consistent with the data (compare the two cohorts' change failure and rework rates in that tier, and the policy for the tier)", d, tier)
		}
	}

	metrics := map[string]func(cohort) *float64{
		"change_failure_rate": func(c cohort) *float64 { return c.ChangeFailureRate },
		"review_hours_median": func(c cohort) *float64 { return c.ReviewHoursMedian },
		"rework_rate":         func(c cohort) *float64 { return c.ReworkRate },
	}
	if len(r.Evidence) < 3 {
		t.Errorf("recommendation: %d evidence items; want at least 3", len(r.Evidence))
	}
	cited := map[string]bool{}
	for i, e := range r.Evidence {
		get, okM := metrics[e.Metric]
		seg, okS := truth.Segments[e.Segment]
		if !okM || !okS || (e.Cohort != "ai" && e.Cohort != "human") {
			t.Errorf("evidence[%d] = %+v: segment must be one of %v, cohort ai or human, metric one of change_failure_rate, review_hours_median, rework_rate", i, e, segments)
			continue
		}
		want := get(seg[e.Cohort])
		tol := 0.005
		if e.Metric == "review_hours_median" {
			tol = 0.05
		}
		if !sameF(e.Value, want, tol) {
			t.Errorf("evidence[%d]: %s %s %s = %s, but the data says %s", i, e.Segment, e.Cohort, e.Metric, fstr(e.Value), fstr(want))
			continue
		}
		cited[e.Segment+"/"+e.Cohort+"/"+e.Metric] = true
	}
	for _, need := range []string{"tier:supervised/ai/change_failure_rate", "tier:supervised/human/change_failure_rate"} {
		if !cited[need] {
			t.Errorf("recommendation: the evidence must include a correct %s (the comparison behind the supervised-tier decision)", strings.ReplaceAll(need, "/", " "))
		}
	}

	v := append([]int(nil), r.Violations...)
	slices.Sort(v)
	if !slices.Equal(v, truth.ProhibitedAIPRs) {
		t.Errorf("recommendation: violations = %v; want the AI-assisted changes that touched the prohibited tier, %v", r.Violations, truth.ProhibitedAIPRs)
	}

	vanity := []string{"lines", "suggestion", "acceptance_rate", "adoption", "commits", "commit_count", "prs_merged", "pr_count", "story_point", "velocity", "tokens"}
	var lower []string
	for _, m := range r.Measures {
		l := strings.ToLower(strings.TrimSpace(m))
		lower = append(lower, l)
		for _, bad := range vanity {
			if strings.Contains(l, bad) {
				t.Errorf("recommendation: %q is an activity (vanity) measure; measure outcomes instead", m)
			}
		}
	}
	for _, need := range []string{"change_failure_rate", "rework_rate"} {
		if !slices.Contains(lower, need) {
			t.Errorf("recommendation: measures must include %q", need)
		}
	}

	for name, text := range map[string]string{"review_policy": r.ReviewPolicy, "cost_control": r.CostControl, "data_boundary": r.DataBoundary} {
		if len(strings.TrimSpace(text)) < 40 || strings.Contains(strings.ToUpper(text), "TODO") {
			t.Errorf("recommendation: %s needs a real policy statement (at least 40 characters, no TODO)", name)
		}
	}
	if _, err := time.Parse("2006-01-02", r.RevisitAfter); err != nil {
		t.Errorf("recommendation: revisit_after %q is not a YYYY-MM-DD date", r.RevisitAfter)
	}
}
GO

info "running the hidden checks against your binary and recommendation"
if ! ( cd "$T/check" && GOVREPORT_BIN="$T/govreport" DATA_ROOT="$T/data" RECO="$W/recommendation.json" go test -count=1 -timeout 120s ./... ) >"$T/.out" 2>&1; then
    grep -E '^(\s+check_test\.go:[0-9]+:|\s{4,}\S|--- FAIL|panic:)' "$T/.out" | sed 's/check_test\.go:[0-9]*: //' | head -n 60 | sed 's/^/    /' >&2
    fail "the report or the recommendation does not meet the contract (list above)."
fi

pass "the numbers match, and the recommendation follows the evidence: restrict where AI-assisted changes fail more, prohibit where policy says so, and measure outcomes."
