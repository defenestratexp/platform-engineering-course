#!/usr/bin/env bash
# l02 verify: grades work/slo-rules.yml and work/alertmanager.yml.
#   1. promtool check rules, and your own work/tests.yml (if present) passes.
#   2. hidden promtool unit tests, four scenarios on checkout's traffic: healthy days with
#      a noisy neighbour, a short blip, a fast burn and recovery, and a slow burn. The
#      grader reads the ALERTS series, so any correct expressions pass.
#   3. both severities carry a summary and a runbook_url annotation.
#   4. amtool check-config, then amtool config routes test for each routing case.
#   5. a real Alertmanager runs your config; the grader posts alerts and checks
#      inhibition and grouping through its API.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/tools.sh"
require_cmd python3

W="$DRILL_DIR/work"
[ -f "$W/slo-rules.yml" ] && [ -f "$W/alertmanager.yml" ] \
    || fail "work/slo-rules.yml or work/alertmanager.yml is missing. Run ./setup.sh first."
need_promtool
need_amtool
need_alertmanager

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
show() { sed 's/^/    /' "$1" | head -n "${2:-30}" >&2; }

# ---------------------------------------------------------------- rules ----
info "promtool check rules"
"$PROMTOOL" check rules "$W/slo-rules.yml" >"$T/out" 2>&1 || { show "$T/out"; fail "work/slo-rules.yml does not pass promtool check rules."; }
if [ -f "$W/tests.yml" ]; then
    info "your tests: promtool test rules work/tests.yml"
    ( cd "$W" && "$PROMTOOL" test rules tests.yml ) >"$T/out" 2>&1 \
        || { show "$T/out"; fail "your own tests in work/tests.yml fail."; }
fi
cp "$W/slo-rules.yml" "$T/slo-rules.yml"

# Traffic in every scenario: checkout serves 2,040 requests a minute (40 of them 404s,
# which are not errors). Its baseline is 0.2 5xx a minute (0.01%). "search" fails a third
# of its requests the whole time and must never trigger the checkout alert.
cat > "$T/healthy.yml" <<'YAML'
rule_files: [slo-rules.yml]
evaluation_interval: 1m
tests:
  - name: healthy
    interval: 1m
    input_series:
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="200"}'
        values: '0 1000+1000x1439'
      - series: 'http_requests_total{job="shop",service="checkout",instance="b",code="200"}'
        values: '0 1000+1000x1439'
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="404"}'
        values: '0 40+40x1439'
      - series: 'http_requests_total{job="shop",service="checkout",instance="b",code="500"}'
        values: '0 0.2+0.2x1439'
      - series: 'http_requests_total{job="shop",service="search",instance="a",code="200"}'
        values: '0 100+100x1439'
      - series: 'http_requests_total{job="shop",service="search",instance="a",code="503"}'
        values: '0 50+50x1439'
    promql_expr_test:
      - expr: count by (alertname) (ALERTS{alertname="Watchdog", alertstate="firing", severity="none"})
        eval_time: 10m
        exp_samples: [{labels: '{alertname="Watchdog"}', value: 1}]
      - expr: count by (service, severity) (ALERTS{alertname="CheckoutErrorBudgetBurn"})
        eval_time: 1h
        exp_samples: []
      - expr: count by (service, severity) (ALERTS{alertname="CheckoutErrorBudgetBurn"})
        eval_time: 12h
        exp_samples: []
      - expr: count by (service, severity) (ALERTS{alertname="CheckoutErrorBudgetBurn"})
        eval_time: 1d
        exp_samples: []
  - name: blip
    interval: 1m
    input_series:
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="200"}'
        values: '0 1000+1000x1503'
      - series: 'http_requests_total{job="shop",service="checkout",instance="b",code="200"}'
        values: '0 1000+1000x1503'
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="404"}'
        values: '0 40+40x1503'
      - series: 'http_requests_total{job="shop",service="checkout",instance="b",code="500"}'
        values: '0 0.2+0.2x1439 518+230x3 1208.2+0.2x59'
      - series: 'http_requests_total{job="shop",service="search",instance="a",code="200"}'
        values: '0 100+100x1503'
      - series: 'http_requests_total{job="shop",service="search",instance="a",code="503"}'
        values: '0 50+50x1503'
    promql_expr_test:
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn", severity="page"})
        eval_time: 1446m
        exp_samples: []
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn", severity="page"})
        eval_time: 1450m
        exp_samples: []
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn", severity="page"})
        eval_time: 1455m
        exp_samples: []
YAML
cat > "$T/fast.yml" <<'YAML'
rule_files: [slo-rules.yml]
evaluation_interval: 1m
tests:
  - name: fast-burn
    interval: 1m
    input_series:
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="200"}'
        values: '0 1000+1000x1514'
      - series: 'http_requests_total{job="shop",service="checkout",instance="b",code="200"}'
        values: '0 1000+1000x1514'
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="404"}'
        values: '0 40+40x1514'
      - series: 'http_requests_total{job="shop",service="checkout",instance="b",code="500"}'
        values: '0 0.2+0.2x1439 518+230x14 3738.2+0.2x59'
      - series: 'http_requests_total{job="shop",service="search",instance="a",code="200"}'
        values: '0 100+100x1514'
      - series: 'http_requests_total{job="shop",service="search",instance="a",code="503"}'
        values: '0 50+50x1514'
    promql_expr_test:
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn", alertstate="firing"})
        eval_time: 1444m
        exp_samples: []
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn", alertstate="firing", severity="page", service="checkout", team="checkout", slo="checkout-availability"})
        eval_time: 1453m
        exp_samples: [{labels: '{severity="page"}', value: 1}]
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn", severity="page"})
        eval_time: 1465m
        exp_samples: []
YAML
cat > "$T/slow.yml" <<'YAML'
rule_files: [slo-rules.yml]
evaluation_interval: 1m
tests:
  - name: slow-burn
    interval: 1m
    input_series:
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="200"}'
        values: '0 1000+1000x5519'
      - series: 'http_requests_total{job="shop",service="checkout",instance="b",code="200"}'
        values: '0 1000+1000x5519'
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="404"}'
        values: '0 40+40x5519'
      - series: 'http_requests_total{job="shop",service="checkout",instance="b",code="500"}'
        values: '0 0.2+0.2x4319 872.2+8.2x1199'
      - series: 'http_requests_total{job="shop",service="search",instance="a",code="200"}'
        values: '0 100+100x5519'
      - series: 'http_requests_total{job="shop",service="search",instance="a",code="503"}'
        values: '0 50+50x5519'
    promql_expr_test:
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn"})
        eval_time: 4440m
        exp_samples: []
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn", alertstate="firing"})
        eval_time: 5040m
        exp_samples: []
      - expr: count by (severity) (ALERTS{alertname="CheckoutErrorBudgetBurn", alertstate="firing", service="checkout", team="checkout", slo="checkout-availability"})
        eval_time: 5520m
        exp_samples: [{labels: '{severity="ticket"}', value: 1}]
YAML
cat > "$T/annotations.yml" <<'YAML'
rule_files: [slo-rules.yml]
evaluation_interval: 1m
tests:
  - name: annotations
    interval: 1m
    input_series:
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="200"}'
        values: '0+1000x40'
      - series: 'http_requests_total{job="shop",service="checkout",instance="a",code="500"}'
        values: '0+1000x40'
    alert_rule_test:
      - eval_time: 30m
        alertname: CheckoutErrorBudgetBurn
        exp_alerts: []
YAML

info "hidden tests: 5 scenarios in parallel (about 30 seconds)"
for f in healthy fast slow annotations; do
    ( cd "$T" && "$PROMTOOL" test rules "$f.yml" >"$T/$f.out" 2>&1; echo $? >"$T/$f.rc" ) &
done
wait
explain() {
    case $1 in
        healthy) echo "healthy days (search failing 33%, checkout fine), or a 4-minute 10% blip: checkout must not alert, Watchdog must fire" ;;
        fast) echo "15 minutes at 10% errors: page by 13 minutes in; 10 minutes after errors stop, no page (not even pending)" ;;
        slow) echo "0.4% errors after three healthy days: nothing at 2h or 12h, a firing ticket (and no page) at 20h" ;;
    esac
}
for f in healthy fast slow; do
    if [ "$(cat "$T/$f.rc")" != 0 ]; then
        grep -E 'name:|expr:|exp:|got:' "$T/$f.out" | sed 's/^ */    /' | head -n 12 >&2
        fail "scenario '$f' ($(explain $f))."
    fi
done

info "annotations on both severities"
anns=$(awk '
    /Labels:\{/ { sev = ""; if (match($0, /severity="[^"]*"/)) sev = substr($0, RSTART + 10, RLENGTH - 11); next }
    /Annotations:\{/ && sev != "" {
        printf "%s %d %d\n", sev, ($0 ~ /runbook_url="https?:\/\/[^"]+"/), ($0 ~ /summary="[^"]+"/); sev = "" }' "$T/annotations.out")
for sev in page ticket; do
    line=$(echo "$anns" | grep "^$sev " | head -n 1)
    [ -n "$line" ] || fail "with checkout at 50% errors for 30 minutes, no CheckoutErrorBudgetBurn alert with severity=\"$sev\" is firing."
    [ "$(echo "$line" | cut -d' ' -f2)" = 1 ] || fail "the $sev alert has no runbook_url annotation (an http or https URL)."
    [ "$(echo "$line" | cut -d' ' -f3)" = 1 ] || fail "the $sev alert has no summary annotation."
done

# --------------------------------------------------------- alertmanager ----
info "amtool check-config"
"$AMTOOL" check-config "$W/alertmanager.yml" >"$T/out" 2>&1 || { show "$T/out"; fail "work/alertmanager.yml does not pass amtool check-config."; }

info "routing cases (amtool config routes test)"
route_case() {
    local want=$1; shift
    local got
    got=$("$AMTOOL" config routes test --config.file="$W/alertmanager.yml" "$@" 2>/dev/null | tail -n 1)
    [ "$got" = "$want" ] || fail "an alert with labels {$*} goes to '$got'; it should go to '$want'."
}
route_case deadmans-switch               alertname=Watchdog severity=none
route_case pager-checkout,slack-checkout alertname=CheckoutErrorBudgetBurn severity=page service=checkout team=checkout slo=checkout-availability
route_case pager-checkout,slack-checkout alertname=CheckoutHighLatency severity=page service=checkout team=checkout
route_case pager-platform                alertname=NodeNotReady severity=page team=platform
route_case pager-platform                alertname=SearchDown severity=page team=search
route_case tickets                       alertname=CheckoutErrorBudgetBurn severity=ticket service=checkout team=checkout
route_case tickets                       alertname=CertExpiresSoon severity=ticket team=platform
route_case slack-platform                alertname=CheckoutErrorBudgetBurn severity=page service=checkout team=checkout env=staging
route_case slack-platform                alertname=DiskFilling severity=ticket team=platform env=staging
route_case blackhole                     alertname=KubeVersionInfo severity=info team=platform
route_case blackhole                     alertname=InfoInhibitor severity=none
route_case slack-platform                alertname=SomethingNew team=checkout

info "a real Alertmanager on your config: inhibition and grouping"
cat > "$T/amcheck.py" <<'PY'
"""Runs a real Alertmanager on the learner's config and checks grouping and inhibition."""
import datetime, json, os, shutil, socket, subprocess, sys, tempfile, time, urllib.request

am_bin, config = sys.argv[1], sys.argv[2]

def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p

def bad(msg):
    print(msg, file=sys.stderr); sys.exit(1)

port = free_port()
base = f"http://127.0.0.1:{port}/api/v2"
data = tempfile.mkdtemp()
log = open(os.path.join(data, "am.log"), "w")
proc = subprocess.Popen([am_bin, f"--config.file={config}", f"--storage.path={data}",
                         f"--web.listen-address=127.0.0.1:{port}", "--cluster.listen-address="],
                        stdout=log, stderr=log)
try:
    def get(path):
        with urllib.request.urlopen(base + path, timeout=5) as r:
            return json.load(r)
    for _ in range(100):
        try:
            get("/status"); break
        except Exception:
            if proc.poll() is not None:
                bad("alertmanager exited at startup; see `alertmanager --config.file=work/alertmanager.yml`")
            time.sleep(0.1)
    else:
        print("alertmanager did not start", file=sys.stderr); sys.exit(2)

    now = datetime.datetime.now(datetime.timezone.utc)
    ends = (now + datetime.timedelta(hours=1)).isoformat()
    starts = now.isoformat()
    def alert(**labels):
        return {"labels": labels, "startsAt": starts, "endsAt": ends,
                "annotations": {"summary": "test alert from verify.sh"}}
    alerts = [
        alert(alertname="CheckoutErrorBudgetBurn", severity="page", service="checkout", team="checkout", slo="checkout-availability"),
        alert(alertname="CheckoutErrorBudgetBurn", severity="ticket", service="checkout", team="checkout", slo="checkout-availability"),
        alert(alertname="SearchErrorBudgetBurn", severity="ticket", service="search", team="search", slo="search-availability"),
        alert(alertname="CheckoutHighLatency", severity="page", service="checkout", team="checkout", instance="pod-a"),
        alert(alertname="CheckoutHighLatency", severity="page", service="checkout", team="checkout", instance="pod-b"),
    ]
    req = urllib.request.Request(base + "/alerts", data=json.dumps(alerts).encode(),
                                 headers={"Content-Type": "application/json"}, method="POST")
    urllib.request.urlopen(req, timeout=5).read()

    def find(got, **want):
        for a in got:
            if all(a["labels"].get(k) == v for k, v in want.items()):
                return a
        return None

    deadline = time.time() + 10
    while True:
        got = get("/alerts")
        tick = find(got, alertname="CheckoutErrorBudgetBurn", severity="ticket")
        if (tick and tick["status"]["inhibitedBy"]) or time.time() > deadline:
            break
        time.sleep(0.5)

    page = find(got, alertname="CheckoutErrorBudgetBurn", severity="page")
    search = find(got, alertname="SearchErrorBudgetBurn")
    if page is None or tick is None or search is None:
        bad("alertmanager did not accept the test alerts")
    if page["status"]["state"] != "active":
        bad(f"the checkout page alert is {page['status']['state']} (inhibited by {page['status']['inhibitedBy']}); a page must never be suppressed by a ticket")
    if not tick["status"]["inhibitedBy"]:
        bad("the checkout ticket alert is not inhibited while a checkout page alert for the same service is firing")
    if search["status"]["inhibitedBy"]:
        bad("the search ticket alert is inhibited by the checkout page alert; inhibition must only apply when the service matches")

    groups = get("/alerts/groups")
    lat = [g for g in groups if g["receiver"]["name"] == "pager-checkout"
           and any(a["labels"].get("alertname") == "CheckoutHighLatency" for a in g["alerts"])]
    if len(lat) != 1:
        bad(f"the two CheckoutHighLatency page alerts (different instance labels) land in {len(lat)} groups for pager-checkout; group pages by alertname and service so they arrive as one notification")
    if len([a for a in lat[0]["alerts"] if a["labels"].get("alertname") == "CheckoutHighLatency"]) != 2:
        bad("the pager-checkout group for CheckoutHighLatency does not contain both alerts")
    mixed = [g for g in groups if g["receiver"]["name"] == "pager-checkout"
             and {a["labels"].get("alertname") for a in g["alerts"]} >= {"CheckoutHighLatency", "CheckoutErrorBudgetBurn"}]
    if mixed:
        bad("pager-checkout puts CheckoutHighLatency and CheckoutErrorBudgetBurn in one group; different alerts should be separate notifications (group by alertname and service)")
finally:
    proc.terminate()
    try:
        proc.wait(5)
    except Exception:
        proc.kill()
    shutil.rmtree(data, ignore_errors=True)
PY
python3 "$T/amcheck.py" "$ALERTMANAGER" "$W/alertmanager.yml" 2>"$T/out"; rc=$?
[ $rc = 2 ] && { show "$T/out"; unrunnable "Alertmanager could not be started."; }
[ $rc = 0 ] || { show "$T/out"; fail "Alertmanager does not behave as the contract asks."; }

pass "burn-rate alerts fire (and stay quiet) when they should, and Alertmanager routes, groups and inhibits them as specified."
