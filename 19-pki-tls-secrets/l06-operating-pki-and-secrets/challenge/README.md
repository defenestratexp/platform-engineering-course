# l06 challenge: certificate alerts that fire before the outage

**Type:** build to a contract (Prometheus alerting rules, graded offline).
**Time:** 45-75 minutes. **Needs:** bash, and `promtool` (downloaded by `setup.sh` if it
isn't on PATH: Prometheus 3.16.0, checksum-verified, cached in `.cache/`).

## The ticket

> **PLAT-2401** · Priority: high · postmortem action item
>
> Last quarter's checkout outage: the shop's certificate expired at 03:10 on a Sunday.
> cert-manager had been failing to renew it for 29 days (the issuer lost its CA Secret in a
> cluster move). Our only alert, `CertificateExpiringSoon` (stored expiry under 7 days),
> did fire six days earlier, into a channel nobody reads, labelled as a page for the wrong
> team. A month before that, the API served an expired certificate for two days after a
> renewal because its pods never reloaded, and nothing fired at all.
>
> Replace the rules. Tickets for things a person should look at this week; pages only when
> clients are about to break or already are.

## Setup

```bash
./setup.sh
```

Copies the current rules to `work/cert-alerts.yml` and finds or downloads `promtool`
(the path is printed). Write your own unit tests while you work; the grader has its own.

## Metrics available

From cert-manager (labels include `namespace`, `name`, `issuer_name`, `issuer_kind`,
`issuer_group`, plus `job` and `instance` from scraping):

| Metric | Meaning |
|---|---|
| `certmanager_certificate_expiration_timestamp_seconds` | notAfter of the stored certificate (epoch seconds) |
| `certmanager_certificate_renewal_timestamp_seconds` | when cert-manager will (or should have) renewed it |
| `certmanager_certificate_ready_status` | 1 for the current `condition` (`True`, `False`, `Unknown`), 0 for the others |

From the blackbox exporter probing each HTTPS endpoint (labels `instance` = the URL,
`job`, `module`):

| Metric | Meaning |
|---|---|
| `probe_success` | 1 if the probe (TCP, TLS handshake with verification, HTTP) succeeded |
| `probe_ssl_earliest_cert_expiry` | earliest notAfter in the served chain; **only present when the TLS handshake succeeded** |

## Contract

`work/cert-alerts.yml` passes `promtool check rules` and defines:

| Alert | Fires when | Labels (exactly these, plus `alertname`) |
|---|---|---|
| `CertificateRenewalOverdue` | a cert-manager Certificate's renewal time passed **more than 1 hour** ago | `severity="ticket"`, `namespace`, `name` |
| `CertificateNotReady` | a Certificate has not been Ready (`condition="True"` is 0) for **30 minutes** | `severity="ticket"`, `namespace`, `name` |
| `TLSCertExpiringSoon` | an endpoint's served chain expires in **under 7 days**, for **10 minutes** | `severity="page"`, `instance` |
| `TLSProbeFailing` | an endpoint's probe has failed for **15 minutes** | `severity="ticket"`, `instance` |

None of them fire when everything is healthy. Annotations (`summary`, `runbook_url`) are
expected on every alert but not graded. Delete or replace the old `CertificateExpiringSoon`.

## Done when

`./verify.sh` prints PASS. It runs unit tests you don't see: renewals that are overdue,
not yet due, and recovered; Certificates that flap; endpoints that are close to expiry,
fine, or failing outright; a served certificate that is about to expire while the stored one
is fresh; and a healthy estate.

## Rules

- No AI assistance.
- Write at least one unit test of your own per alert (`work/tests.yml`), and run it with
  `promtool test rules`.
- In `MY-NOTES.md`, write the runbook entry each alert links to.

## Clean up

`rm -rf work .cache`. Nothing runs in the background.
