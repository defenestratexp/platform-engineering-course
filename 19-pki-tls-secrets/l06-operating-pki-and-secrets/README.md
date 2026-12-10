# l06 Operating PKI and secrets

By the end you can monitor certificate expiry so that it never becomes an outage, write
rotation runbooks for certificates, CAs and credentials, run the first hour of a leaked-key
incident, and review a design for its certificate and secret handling with a checklist.

[l01](../l01-pki-fundamentals/)-[l05](../l05-secrets-delivery/) built the pieces;
[12/l02](../../12-observability/l02-alerting-and-slos/) covered alerting rules and
Alertmanager. This lesson is day 2: what to watch, what to do when it fires, and what to
ask before anything ships.

## Why it matters on a platform team

Expired certificates are among the most common causes of large outages, and almost none of
them were technically hard: the renewal failed weeks earlier and nobody was told, or the new
certificate was on disk and the process never reloaded it. Leaked credentials are the
other recurring incident, and the response is a sequence that is easy to get wrong under
pressure (clean up first, rotate later). Both are operational discipline more than
cryptography, which is why they land on the platform team.

## Concepts

### Watch what is served, not only what is stored

There are three different "expiry" facts, and each misses something:

| Signal | Source | Catches | Misses |
|---|---|---|---|
| **stored** certificate expiry | cert-manager metrics (`certmanager_certificate_expiration_timestamp_seconds`), a Secret scanner | certificates cert-manager knows about | certificates it doesn't manage; renewed-but-not-loaded |
| **renewal health** | `certmanager_certificate_renewal_timestamp_seconds`, `certmanager_certificate_ready_status` | a broken issuer weeks before expiry | servers that never reload |
| **served** certificate expiry | a TLS probe (blackbox exporter `probe_ssl_earliest_cert_expiry`, uptime checks) | what clients actually receive, from any source | certificates nobody probes |

You need the second and the third. The renewal alert tells you early that automation is
broken ("renewal was due an hour ago and hasn't happened"), while there's still a third of
the lifetime left. The served-certificate alert is the backstop that catches everything
else, including the classic "renewed in the Secret, old one still in memory".

Two traps in the served-certificate alert:

- **When the handshake fails, there is no expiry series.** The blackbox exporter exposes
  `probe_ssl_earliest_cert_expiry` only for successful TLS connections. An already-expired
  or untrusted certificate makes the metric vanish, and an alert on "expires in less than 7
  days" goes quiet exactly when things are worst. Alert on `probe_success == 0` as well.
- **`earliest` means the whole chain.** An intermediate that expires soon shows up here
  even if the leaf is fresh. That's a feature.

Thresholds follow lifetimes. With 90-day certificates renewing at 60 days, "served
certificate has less than 7 days" means two layers of automation have failed: page. With
24-hour mesh certificates, a 7-day threshold would always fire; alert on mesh CA health and
certificate age instead.

Labels matter for routing: alert on stable identifiers (`namespace` and `name` of the
Certificate, `instance` of the probe) and aggregate the rest away, so the alert routes to
the right team and doesn't split when an exporter pod restarts.

### An inventory you can trust

You can't monitor what you don't know exists. Sources, in order of usefulness:

1. Issuers' own records: Google CAS and AWS Private CA list what they issued; cert-manager
   has a `Certificate` per managed certificate.
2. Probes of every endpoint in DNS and every load balancer listener.
3. Scans: Secrets of type `kubernetes.io/tls` across clusters, certificate files on hosts,
   public Certificate Transparency logs for your domains (every public certificate is
   logged there; unknown ones are worth a look).
4. Webhook `caBundle`s, kubeconfig CA data, and client certificates in kubeconfigs: the
   ones that cause the most surprising outages.

### Rotation runbooks

Write one per class, not per certificate. Each answers: who triggers it, what overlaps,
how you verify, how you roll back.

**Leaf certificate (automated).** Normally nothing to do. The runbook is for when renewal
is stuck: read the Certificate and CertificateRequest status (l04), fix the issuer, force
a renewal, confirm the **served** certificate changed (`s_client -servername`), and reload
consumers that don't watch files.

**Intermediate CA.** Issue the new intermediate from the root; distribute any updated
chain; switch issuance to it; leaves from the old one age out within one leaf lifetime;
then retire the old intermediate. Clients trust the root, so nothing changes for them,
provided servers send the new intermediate in their chains.

**Root CA.** The slow one:

1. Create the new root (and an intermediate under it).
2. Add the new root to every trust bundle **alongside** the old one. Wait until every
   client has it (bundle distribution, image rebuilds, devices). This is the long part.
3. Switch issuance to the new hierarchy. Leaves age out.
4. Remove the old root from bundles once nothing chains to it.

Cross-signing (the new root also signed by the old one) can shorten step 2 for clients you
can't update.

**Credentials (passwords, API keys).** Overlap, don't swap (07/l03): create the new value
as a new version in the store, let delivery carry it (l05), confirm consumers use it, then
revoke the old one at the provider and disable the old version.

**Encryption keys (KEKs).** Rotate the KMS key's primary version (Cloud KMS can do it on a
schedule); new writes use it; old versions must stay enabled until data is re-encrypted.
Never destroy a key version that still protects data.

### When a key or credential leaks

The sequence, and the reason for the order:

1. **Contain: rotate or revoke first.** The value is out; deleting the commit or the log
   line doesn't take it back. For a credential: new value, consumers moved, old value
   revoked. For a certificate's private key: issue a new key and certificate, deploy,
   revoke the old certificate, and remember most clients won't check revocation, so the
   old certificate stays usable until it expires (another reason for short lifetimes).
2. **Scope: what could the holder do, and since when?** The credential's permissions, its
   exposure window (when it leaked, when it was revoked), and the audit logs: Secret
   Manager Data Access logs, Cloud Audit Logs or CloudTrail for the identity, database and
   API provider logs.
3. **Look for use.** Access from unexpected addresses or identities during the window.
4. **Clean up** the place it leaked (history rewrite, log purge) if policy requires, and
   expect copies to exist anyway.
5. **Fix the cause** and add the detection that would have caught it sooner (secret
   scanning in CI and on logs, 11/l02).

**A CA key** is the worst case: every certificate it signed is suspect, and any
certificate an attacker signs with it is trusted. Revoke the intermediate at the root (and
make sure clients see that revocation, or remove it from bundles), stand up a new
intermediate, and reissue everything under it. For a compromised root, the root rotation
above, under time pressure. This is the scenario that justifies offline roots, managed CAs
with non-exportable keys, and `pathlen:0`.

### Design-review checklist

Ask these of any new service or platform component before it ships:

**Certificates**

- Which hierarchy issues its certificates, and is that hierarchy for this purpose only?
- Who can request certificates for its names (issuer scope, approval policy)?
- Lifetime, and what renews it? Does the process reload renewed certificates without a
  restart, and has anyone watched it happen?
- What does it trust, where does that bundle come from, and what happens at a CA rotation?
- Is the served certificate probed and alerted on?
- If it uses mTLS: required (not optional), the right client CA, identity from the URI
  SAN, exact-match authorization.

**Secrets**

- Where is each secret's source of truth, and who owns it?
- Which identity fetches it, and what else can that identity read?
- Can anything other than the consuming workload read it in the cluster (RBAC, pod
  creation in the namespace, the dashboard, Helm release records)?
- How long does a rotation take to reach the running process? Is there an overlap?
- Is it a secret at all? (Workload Identity instead of a key file; IAM database
  authentication instead of a password.)
- Are reads audited, and would anyone notice an unusual read?

## Try it

**1. Probe a served certificate's expiry** the way a blackbox exporter does, with OpenSSL:

```bash
end=$(openssl s_client -connect example.com:443 -servername example.com </dev/null 2>/dev/null \
  | openssl x509 -noout -enddate | cut -d= -f2)
echo "days left: $(( ( $(date -d "$end" +%s) - $(date +%s) ) / 86400 ))"
```

**2. Watch the missing-series trap in PromQL terms.** If you have a Prometheus with the
blackbox exporter, query `probe_ssl_earliest_cert_expiry` and `probe_success` for an
endpoint with a broken chain: the first returns nothing for it, the second returns 0.
Without one, reason it through with the `promtool` you'll use in the challenge
(`./challenge/tools.sh` downloads it):

```bash
cat > /tmp/try-rules.yml <<'EOF'
groups:
  - name: try
    rules:
      - alert: ExpiresSoon
        expr: probe_ssl_earliest_cert_expiry - time() < 7 * 86400
EOF
cat > /tmp/try-test.yml <<'EOF'
rule_files: [try-rules.yml]
tests:
  - interval: 1m
    input_series:
      - series: 'probe_success{instance="broken"}'
        values: '0x30'
    alert_rule_test:
      - eval_time: 20m
        alertname: ExpiresSoon
        exp_alerts: []
EOF
PROMTOOL=$(./challenge/tools.sh | awk '{print $2}')
(cd /tmp && "$PROMTOOL" test rules try-test.yml)
rm -f /tmp/try-rules.yml /tmp/try-test.yml
```

The test passes: an endpoint whose TLS is completely broken raises no expiry alert.

**3. Find every TLS Secret on a cluster and its expiry** (here on `practice`):

```bash
kubectl --context k3d-practice get secrets -A --field-selector type=kubernetes.io/tls -o json \
  | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name) \(.data["tls.crt"])"' \
  | while read -r name crt; do
      printf '%s ' "$name"; echo "$crt" | base64 -d | openssl x509 -noout -enddate 2>/dev/null || echo "(unreadable)"
    done
```

An empty result is normal on a fresh `practice` cluster; try it on `course-m19` after l04.

## Common mistakes

- **Alerting only on stored expiry.** The served certificate is what breaks clients.
- **Alerting only on served expiry with no `probe_success` alert.** The alert disappears
  when the certificate fails completely.
- **The same threshold for every certificate.** 7 days is late for 90-day certificates and
  meaningless for 24-hour ones.
- **Alerts that keep every exporter label.** They split and re-fire on exporter restarts
  and can't be routed by owner.
- **Cleaning up a leak before rotating.** The value is already copied.
- **Revoking a certificate and assuming clients notice.** Most internal clients don't
  check.
- **Root rotation without a trust overlap**, or removing the old root before every client
  has the new one.
- **No runbook for the CA** because "it's automated". The automation is what breaks.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Expiry of managed LB certificates | Certificate Manager and Google-managed certificates renew themselves; Cloud Monitoring uptime checks alert on served certificate expiry | ACM renews and emits `ACM Certificate Approaching Expiration` events (EventBridge); CloudWatch `DaysToExpiry` metric |
| Probing endpoints | Cloud Monitoring uptime checks (with SSL expiry alerting), or blackbox exporter on Managed Service for Prometheus | CloudWatch Synthetics, or blackbox exporter on Amazon Managed Prometheus |
| Rotation of store values | Secret Manager rotation schedules → Pub/Sub → your rotator | Secrets Manager managed rotation (Lambda) |
| KMS key rotation | Cloud KMS automatic rotation period on the key | AWS KMS automatic annual (configurable) rotation |
| Who read a secret | Data Access audit logs for Secret Manager | CloudTrail `GetSecretValue` |
| Leaked credential detection | Secret scanning in CI; Security Command Center findings for exposed keys (check current coverage) | Secret scanning in CI; GuardDuty findings for credential misuse |

## Check yourself

1. Why alert on cert-manager's renewal time rather than only on expiry?
2. The served-certificate alert never fired, yet the endpoint served an expired
   certificate for an hour. How?
3. A 90-day certificate renews at 60 days. What thresholds would you choose for a ticket
   and a page, and on which signals?
4. A Secret was renewed, the probe shows the old certificate. Name two likely causes.
5. An API key was committed to a repo an hour ago. Put these in order: rewrite history,
   check provider logs for use, revoke the key, deploy a new key to consumers.
6. During a root rotation, why do you wait between adding the new root to bundles and
   issuing from it?

<details>
<summary>Answers</summary>

1. A failed renewal is visible the moment the renewal time passes, with a third of the
   lifetime left to fix it. An expiry alert only fires when that margin is nearly gone.
2. When the handshake fails (expired, untrusted), the probe exposes no expiry series, so
   an expression on it has nothing to fire on. Alert on `probe_success == 0` too.
3. Ticket when the renewal is overdue (renewal time passed by an hour or so) or the
   Certificate isn't Ready for a while; page when the **served** certificate has under 7
   days left (or the probe fails), because by then automation has failed twice.
4. The server reads certificates once at start and wasn't reloaded; or it serves a
   different Secret than the one renewed (wrong `secretName`, another replica or load
   balancer still holding the old one).
5. Deploy a new key to consumers, revoke the old key (rotation, overlapping as little as
   possible), check provider logs for use during the window, then rewrite history if
   policy requires it.
6. Clients that don't have the new root yet would reject every certificate issued under
   it. The wait lets bundle distribution reach every client first.

</details>

## The challenge

[challenge/README.md](challenge/README.md): replace the platform's single "expires in 7
days" alert with rules that ticket on broken renewals and page on what clients actually
receive, graded by unit tests you don't see.

## Further reading

- *Kubernetes Secrets Management* (Soto Bueno & Block), ch. 3 (rotating values and
  encryption keys, and why rotating a key doesn't un-leak data) and ch. 6 (rotation through
  the CSI driver).
- *Production Kubernetes* (Rosso et al.), ch. 7 "Secret Management" and ch. 9
  "Observability" (alerting, blackbox probes).
- *Cloud Native DevOps with Kubernetes*, 2nd ed. (Domingus & Arundel), ch. 16 (alerting
  practice).
- cert-manager: [Prometheus metrics](https://cert-manager.io/docs/devops-tips/prometheus-metrics/).
- Prometheus blackbox exporter: <https://github.com/prometheus/blackbox_exporter>.
- Google Cloud: [Cloud KMS key rotation](https://cloud.google.com/kms/docs/key-rotation),
  [uptime checks](https://cloud.google.com/monitoring/uptime-checks),
  [Secret Manager audit logging](https://cloud.google.com/secret-manager/docs/audit-logging).
- AWS: [ACM certificate expiry monitoring](https://docs.aws.amazon.com/acm/latest/userguide/acm-bestpractices.html).
