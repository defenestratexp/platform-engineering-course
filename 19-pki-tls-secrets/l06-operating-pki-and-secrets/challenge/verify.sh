#!/usr/bin/env bash
# l06 verify: checks work/cert-alerts.yml with promtool, then runs a set of rule unit tests
# the README doesn't show: synthetic cert-manager and blackbox-exporter series that should
# and should not page or ticket. Any rules that behave as the contract says pass.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
. "$DRILL_DIR/tools.sh"
need_promtool
RULES="$DRILL_DIR/work/cert-alerts.yml"
[ -s "$RULES" ] || fail "work/cert-alerts.yml is missing. Run ./setup.sh."

out=$("$PROMTOOL" check rules "$RULES" 2>&1) || fail "promtool check rules fails: $(tail -3 <<<"$out")"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
# promtool compares annotations exactly, and yours are your own business: test a copy of
# the rules with every annotations block removed.
awk '
    skip && match($0, /[^ ]/) && RSTART - 1 <= ind { skip = 0 }
    skip { next }
    /^[ ]*annotations:[ ]*$/ { match($0, /[^ ]/); ind = RSTART - 1; skip = 1; next }
    /^[ ]*annotations:[ ]*\{.*\}[ ]*$/ { next }
    { print }
' "$RULES" >"$T/rules.yml"

# Each test is its own file so a failure names the behaviour that's wrong.
# promtool's clock starts at 0, so "time()" in a test is the eval time in seconds.
CM='job="cert-manager", instance="192.0.2.12:9402", issuer_name="shop-ca", issuer_kind="ClusterIssuer", issuer_group="cert-manager.io"'
BB='job="blackbox-tls", module="tls_connect"'

t() { # <file name> <description>; test body on stdin
    printf '%s\n' "$2" >"$T/$1.desc"
    { printf 'rule_files: [rules.yml]\nevaluation_interval: 1m\ntests:\n'; cat; } >"$T/$1.yml"
}

t 01-renewal-overdue "a cert-manager certificate whose renewal time passed 2h ago and still hasn't renewed opens a ticket (CertificateRenewalOverdue, severity=ticket, labels namespace and name)" <<EOF
  - interval: 5m
    input_series:
      # renewal was due at t=1h; nothing renewed it
      - series: 'certmanager_certificate_renewal_timestamp_seconds{$CM, namespace="shop", name="shop-tls"}'
        values: '3600x60'
      - series: 'certmanager_certificate_expiration_timestamp_seconds{$CM, namespace="shop", name="shop-tls"}'
        values: '2595600x60'
    alert_rule_test:
      - eval_time: 3h
        alertname: CertificateRenewalOverdue
        exp_alerts:
          - exp_labels: {severity: ticket, namespace: shop, name: shop-tls}
      - eval_time: 3h
        alertname: CertificateExpiringSoon
        exp_alerts: []
EOF

t 02-renewal-not-yet "a certificate whose renewal time is only 30 minutes past, or still ahead, does not alert" <<EOF
  - interval: 5m
    input_series:
      - series: 'certmanager_certificate_renewal_timestamp_seconds{$CM, namespace="shop", name="shop-tls"}'
        values: '3600x60'
      - series: 'certmanager_certificate_renewal_timestamp_seconds{$CM, namespace="shop", name="api-tls"}'
        values: '864000x60'
    alert_rule_test:
      - eval_time: 90m
        alertname: CertificateRenewalOverdue
        exp_alerts: []
EOF

t 03-renewal-done "when cert-manager renews (the renewal time moves forward), the overdue alert resolves" <<EOF
  - interval: 5m
    input_series:
      # overdue from t=2h; renewed at t=4h (next renewal 60 days out)
      - series: 'certmanager_certificate_renewal_timestamp_seconds{$CM, namespace="shop", name="shop-tls"}'
        values: '3600x48 5198400x24'
    alert_rule_test:
      - eval_time: 3h
        alertname: CertificateRenewalOverdue
        exp_alerts:
          - exp_labels: {severity: ticket, namespace: shop, name: shop-tls}
      - eval_time: 5h
        alertname: CertificateRenewalOverdue
        exp_alerts: []
EOF

t 04-not-ready "a Certificate that has been not Ready for 30 minutes opens a ticket (CertificateNotReady); a 10-minute blip does not" <<EOF
  - interval: 5m
    input_series:
      - series: 'certmanager_certificate_ready_status{$CM, namespace="shop", name="shop-tls", condition="True"}'
        values: '0x20'
      - series: 'certmanager_certificate_ready_status{$CM, namespace="shop", name="shop-tls", condition="False"}'
        values: '1x20'
      - series: 'certmanager_certificate_ready_status{$CM, namespace="shop", name="shop-tls", condition="Unknown"}'
        values: '0x20'
      - series: 'certmanager_certificate_ready_status{$CM, namespace="shop", name="api-tls", condition="True"}'
        values: '0 0 0 1x17'
      - series: 'certmanager_certificate_ready_status{$CM, namespace="shop", name="api-tls", condition="False"}'
        values: '1 1 1 0x17'
      - series: 'certmanager_certificate_ready_status{$CM, namespace="shop", name="api-tls", condition="Unknown"}'
        values: '0x20'
    alert_rule_test:
      - eval_time: 40m
        alertname: CertificateNotReady
        exp_alerts:
          - exp_labels: {severity: ticket, namespace: shop, name: shop-tls}
      - eval_time: 20m
        alertname: CertificateNotReady
        exp_alerts: []
EOF

t 05-served-expiring "an endpoint serving a certificate with under 7 days left pages (TLSCertExpiringSoon, severity=page, label instance) once it has been true for 10 minutes; one with 30 days left does not" <<EOF
  - interval: 1m
    input_series:
      # expires at 5 days
      - series: 'probe_ssl_earliest_cert_expiry{$BB, instance="https://shop.example.com"}'
        values: '432000x60'
      - series: 'probe_success{$BB, instance="https://shop.example.com"}'
        values: '1x60'
      # expires at 30 days
      - series: 'probe_ssl_earliest_cert_expiry{$BB, instance="https://api.example.com"}'
        values: '2592000x60'
      - series: 'probe_success{$BB, instance="https://api.example.com"}'
        values: '1x60'
    alert_rule_test:
      - eval_time: 5m
        alertname: TLSCertExpiringSoon
        exp_alerts: []
      - eval_time: 20m
        alertname: TLSCertExpiringSoon
        exp_alerts:
          - exp_labels: {severity: page, instance: "https://shop.example.com"}
EOF

t 06-served-not-stored "the certificate SERVED can be about to expire while cert-manager's copy is fresh (the pod never reloaded it): the served-certificate alert still pages" <<EOF
  - interval: 1m
    input_series:
      - series: 'certmanager_certificate_expiration_timestamp_seconds{$CM, namespace="shop", name="shop-tls"}'
        values: '7776000x60'
      - series: 'certmanager_certificate_renewal_timestamp_seconds{$CM, namespace="shop", name="shop-tls"}'
        values: '5184000x60'
      - series: 'probe_ssl_earliest_cert_expiry{$BB, instance="https://shop.example.com"}'
        values: '259200x60'
      - series: 'probe_success{$BB, instance="https://shop.example.com"}'
        values: '1x60'
    alert_rule_test:
      - eval_time: 30m
        alertname: TLSCertExpiringSoon
        exp_alerts:
          - exp_labels: {severity: page, instance: "https://shop.example.com"}
      - eval_time: 30m
        alertname: CertificateRenewalOverdue
        exp_alerts: []
EOF

t 07-probe-failing "when the TLS probe fails (expired or untrusted certificate: no expiry series at all), a ticket opens after 15 minutes (TLSProbeFailing, severity=ticket, label instance); a 5-minute failure does not" <<EOF
  - interval: 1m
    input_series:
      - series: 'probe_success{$BB, instance="https://ledger.example.com"}'
        values: '0x60'
      - series: 'probe_success{$BB, instance="https://search.example.com"}'
        values: '0x4 1x55'
      - series: 'probe_ssl_earliest_cert_expiry{$BB, instance="https://search.example.com"}'
        values: '_x4 2592000x55'
    alert_rule_test:
      - eval_time: 10m
        alertname: TLSProbeFailing
        exp_alerts: []
      - eval_time: 30m
        alertname: TLSProbeFailing
        exp_alerts:
          - exp_labels: {severity: ticket, instance: "https://ledger.example.com"}
      - eval_time: 30m
        alertname: TLSCertExpiringSoon
        exp_alerts: []
EOF

t 08-quiet "a healthy estate raises nothing at all" <<EOF
  - interval: 5m
    input_series:
      - series: 'certmanager_certificate_renewal_timestamp_seconds{$CM, namespace="shop", name="shop-tls"}'
        values: '5184000x40'
      - series: 'certmanager_certificate_expiration_timestamp_seconds{$CM, namespace="shop", name="shop-tls"}'
        values: '7776000x40'
      - series: 'certmanager_certificate_ready_status{$CM, namespace="shop", name="shop-tls", condition="True"}'
        values: '1x40'
      - series: 'probe_ssl_earliest_cert_expiry{$BB, instance="https://shop.example.com"}'
        values: '7776000x40'
      - series: 'probe_success{$BB, instance="https://shop.example.com"}'
        values: '1x40'
    alert_rule_test:
      - eval_time: 3h
        alertname: CertificateRenewalOverdue
        exp_alerts: []
      - eval_time: 3h
        alertname: CertificateNotReady
        exp_alerts: []
      - eval_time: 3h
        alertname: TLSCertExpiringSoon
        exp_alerts: []
      - eval_time: 3h
        alertname: TLSProbeFailing
        exp_alerts: []
EOF

FAILS=()
for f in "$T"/[0-9]*.yml; do
    name=$(basename "$f" .yml)
    if ! (cd "$T" && "$PROMTOOL" test rules "$name.yml") >"$T/$name.out" 2>&1; then
        detail=$(grep -E 'alertname|exp:|got:|error|FAILED' "$T/$name.out" | grep -v '^ *$' | head -4 | sed 's/^ */      /')
        FAILS+=("$(cat "$T/$name.desc")"$'\n'"$detail")
    fi
done

if [ ${#FAILS[@]} -gt 0 ]; then
    for m in "${FAILS[@]}"; do printf '  - %s\n' "$m" >&2; done
    fail "${#FAILS[@]} of the expected behaviours are wrong (above)."
fi
pass "the rules ticket on overdue or failing renewals, page on what's actually served, and stay quiet when all is well"
