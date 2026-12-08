#!/usr/bin/env bash
# l01 verify: grades work/rules.yml with promtool.
#   1. promtool check rules: the file parses and every rule is valid PromQL.
#   2. your own work/tests.yml (if present) passes.
#   3. hidden unit tests: a different set of series from the starter's, with known
#      answers. Each recording rule must return exactly one series per service (or per
#      instance), with only that label, and the right value.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/tools.sh"

W="$DRILL_DIR/work"
[ -f "$W/rules.yml" ] || fail "work/rules.yml does not exist. Run ./setup.sh first."
need_promtool

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
show() { sed 's/^/    /' "$1" | head -n "${2:-40}" >&2; }

info "promtool check rules"
"$PROMTOOL" check rules "$W/rules.yml" >"$T/out" 2>&1 || { show "$T/out"; fail "work/rules.yml does not pass promtool check rules."; }

if [ -f "$W/tests.yml" ]; then
    info "your tests: promtool test rules work/tests.yml"
    ( cd "$W" && "$PROMTOOL" test rules tests.yml ) >"$T/out" 2>&1 \
        || { show "$T/out"; fail "your own tests in work/tests.yml fail. Fix the rules (or the test's expected value) first."; }
fi

cp "$W/rules.yml" "$T/rules.yml"
cat > "$T/grade.yml" <<'YAML'
# Hidden series. At 70m (the evaluation time), over the last 5 minutes:
#   api:      2 instances; 200s at 10/s each, 404s at 1/s, 500s and 503s at 0.5/s each
#             (one 503 counter resets: its pod restarted)
#   checkout: 1 instance; 200s at 5/s, 429s at 0.2/s, no 5xx at all
#   node n1:  2 CPUs, busy 60% on average; load1 = 3
#   node n2:  2 CPUs, busy 10%; load1 = 0.5
rule_files: [rules.yml]
evaluation_interval: 1m
tests:
  - interval: 1m
    input_series:
      - {series: 'http_requests_total{job="web",service="api",instance="a",code="200"}', values: '0+600x80'}
      - {series: 'http_requests_total{job="web",service="api",instance="b",code="200"}', values: '0+600x80'}
      - {series: 'http_requests_total{job="web",service="api",instance="a",code="500"}', values: '0+30x80'}
      - {series: 'http_requests_total{job="web",service="api",instance="b",code="404"}', values: '0+60x80'}
      - {series: 'http_requests_total{job="web",service="api",instance="b",code="503"}', values: '0+30x66 30+30x13'}
      - {series: 'http_requests_total{job="web",service="checkout",instance="a",code="200"}', values: '0+300x80'}
      - {series: 'http_requests_total{job="web",service="checkout",instance="a",code="429"}', values: '0+12x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="a",le="0.05"}', values: '0+300x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="a",le="0.1"}', values: '0+540x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="a",le="0.25"}', values: '0+594x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="a",le="0.5"}', values: '0+600x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="a",le="1"}', values: '0+600x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="a",le="+Inf"}', values: '0+600x80'}
      - {series: 'http_request_duration_seconds_count{job="web",service="api",instance="a"}', values: '0+600x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="b",le="0.05"}', values: '0+60x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="b",le="0.1"}', values: '0+120x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="b",le="0.25"}', values: '0+300x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="b",le="0.5"}', values: '0+480x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="b",le="1"}', values: '0+594x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="api",instance="b",le="+Inf"}', values: '0+600x80'}
      - {series: 'http_request_duration_seconds_count{job="web",service="api",instance="b"}', values: '0+600x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="checkout",instance="a",le="0.05"}', values: '0+240x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="checkout",instance="a",le="0.1"}', values: '0+288x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="checkout",instance="a",le="0.25"}', values: '0+300x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="checkout",instance="a",le="0.5"}', values: '0+300x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="checkout",instance="a",le="1"}', values: '0+300x80'}
      - {series: 'http_request_duration_seconds_bucket{job="web",service="checkout",instance="a",le="+Inf"}', values: '0+300x80'}
      - {series: 'http_request_duration_seconds_count{job="web",service="checkout",instance="a"}', values: '0+300x80'}
      - {series: 'node_cpu_seconds_total{job="node",instance="n1",cpu="0",mode="idle"}', values: '0+30x80'}
      - {series: 'node_cpu_seconds_total{job="node",instance="n1",cpu="0",mode="user"}', values: '0+30x80'}
      - {series: 'node_cpu_seconds_total{job="node",instance="n1",cpu="1",mode="idle"}', values: '0+18x80'}
      - {series: 'node_cpu_seconds_total{job="node",instance="n1",cpu="1",mode="user"}', values: '0+42x80'}
      - {series: 'node_cpu_seconds_total{job="node",instance="n2",cpu="0",mode="idle"}', values: '0+54x80'}
      - {series: 'node_cpu_seconds_total{job="node",instance="n2",cpu="0",mode="user"}', values: '0+6x80'}
      - {series: 'node_cpu_seconds_total{job="node",instance="n2",cpu="1",mode="idle"}', values: '0+54x80'}
      - {series: 'node_cpu_seconds_total{job="node",instance="n2",cpu="1",mode="user"}', values: '0+6x80'}
      - {series: 'node_load1{job="node",instance="n1"}', values: '3+0x80'}
      - {series: 'node_load1{job="node",instance="n2"}', values: '0.5+0x80'}
    promql_expr_test:
      # service:http_requests:rate5m
      - expr: count(service:http_requests:rate5m)
        eval_time: 70m
        exp_samples: [{labels: '{}', value: 2}]
      - expr: abs(service:http_requests:rate5m{service="api"} - 22) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="api"}', value: 1}]
      - expr: abs(service:http_requests:rate5m{service="checkout"} - 5.2) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="checkout"}', value: 1}]
      # service:http_requests_errors:ratio_rate5m
      - expr: count(service:http_requests_errors:ratio_rate5m)
        eval_time: 70m
        exp_samples: [{labels: '{}', value: 2}]
      - expr: abs(service:http_requests_errors:ratio_rate5m{service="api"} - 0.04545454545) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="api"}', value: 1}]
      - expr: abs(service:http_requests_errors:ratio_rate5m{service="checkout"} - 0) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="checkout"}', value: 1}]
      # service:http_request_duration_seconds:p99_5m
      - expr: count(service:http_request_duration_seconds:p99_5m)
        eval_time: 70m
        exp_samples: [{labels: '{}', value: 2}]
      - expr: abs(service:http_request_duration_seconds:p99_5m{service="api"} - 0.9736842105) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="api"}', value: 1}]
      - expr: abs(service:http_request_duration_seconds:p99_5m{service="checkout"} - 0.2125) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="checkout"}', value: 1}]
      # service:http_requests_slow:ratio_rate5m
      - expr: count(service:http_requests_slow:ratio_rate5m)
        eval_time: 70m
        exp_samples: [{labels: '{}', value: 2}]
      - expr: abs(service:http_requests_slow:ratio_rate5m{service="api"} - 0.255) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="api"}', value: 1}]
      - expr: abs(service:http_requests_slow:ratio_rate5m{service="checkout"} - 0) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="checkout"}', value: 1}]
      # service:http_requests_errors:increase1h
      - expr: count(service:http_requests_errors:increase1h)
        eval_time: 70m
        exp_samples: [{labels: '{}', value: 2}]
      - expr: abs(service:http_requests_errors:increase1h{service="api"} - 3600) < bool 0.01
        eval_time: 70m
        exp_samples: [{labels: '{service="api"}', value: 1}]
      - expr: abs(service:http_requests_errors:increase1h{service="checkout"} - 0) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{service="checkout"}', value: 1}]
      # instance:node_cpu_utilisation:ratio_rate5m
      - expr: count(instance:node_cpu_utilisation:ratio_rate5m)
        eval_time: 70m
        exp_samples: [{labels: '{}', value: 2}]
      - expr: abs(instance:node_cpu_utilisation:ratio_rate5m{instance="n1"} - 0.6) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{instance="n1"}', value: 1}]
      - expr: abs(instance:node_cpu_utilisation:ratio_rate5m{instance="n2"} - 0.1) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{instance="n2"}', value: 1}]
      # instance:node_load1_per_cpu:ratio
      - expr: count(instance:node_load1_per_cpu:ratio)
        eval_time: 70m
        exp_samples: [{labels: '{}', value: 2}]
      - expr: abs(instance:node_load1_per_cpu:ratio{instance="n1"} - 1.5) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{instance="n1"}', value: 1}]
      - expr: abs(instance:node_load1_per_cpu:ratio{instance="n2"} - 0.25) < bool 1e-06
        eval_time: 70m
        exp_samples: [{labels: '{instance="n2"}', value: 1}]
YAML

info "hidden tests: promtool test rules (7 recording rules, 2 services, 2 nodes)"
( cd "$T" && "$PROMTOOL" test rules grade.yml ) >"$T/out" 2>&1 || {
    grep -E 'expr:|exp:|got:' "$T/out" | sed 's/^ */    /' | head -n 30 >&2
    cat >&2 <<'MSG'
    (each failing check is shown as the expression the grader ran, then exp/got.
     "got: nil" means your rule returned no series for that label; extra labels such as
     instance or job in "got" mean the rule did not aggregate them away.)
MSG
    fail "one or more recording rules give the wrong answer on the hidden series."
}

pass "all seven recording rules answer correctly on series they have never seen."
