# l04 cert-manager on Kubernetes

By the end you can explain how cert-manager turns a `Certificate` into a Secret and keeps
it renewed, choose between Issuers and ClusterIssuers (and between ACME, a CA in a Secret,
Vault and a cloud CA), wire certificates into Ingress and Gateway, distribute a private
root to the clients that need it, and debug a certificate that never becomes Ready.

[06/l05](../../06-kubernetes-networking/l05-ingress-gateway-api/) used TLS Secrets on an
Ingress and mentioned cert-manager; [l01](../l01-pki-fundamentals/) explained what is in
the certificates. This lesson is the machinery in between.

## Why it matters on a platform team

On almost every Kubernetes platform, cert-manager is the component that issues and renews
ingress certificates, webhook serving certificates, internal service certificates and
sometimes mesh workload certificates. The platform team owns the issuers (which CA, which
names each team may request, where the CA key lives) and the alerting. When it breaks,
nothing happens immediately; certificates just stop renewing, and the outage arrives
weeks later on a weekend.

## Concepts

### The objects

| Kind | Scope | What it is |
|---|---|---|
| `Issuer` | namespace | a signer usable only by Certificates in the same namespace |
| `ClusterIssuer` | cluster | a signer usable from any namespace |
| `Certificate` | namespace | the desired certificate: names, lifetime, key, which issuer, and the Secret to write |
| `CertificateRequest` | namespace | one signing attempt (a CSR sent to an issuer); created by cert-manager for each issuance |
| `Order`, `Challenge` | namespace | ACME only: one order per request, one challenge per name to prove control |

The output is an ordinary Secret of type `kubernetes.io/tls` with `tls.crt` (the leaf
followed by the chain), `tls.key`, and, for CA-based issuers, `ca.crt`. Anything that
reads TLS Secrets (ingress controllers, Gateway implementations, apps) consumes it
without knowing about cert-manager.

### What the controller does

For each `Certificate`, cert-manager's controller keeps checking whether the Secret holds
a certificate that matches the spec and is not yet due for renewal. When it isn't (no
Secret, spec changed, renewal time reached, or someone asked for a renewal):

1. It generates a private key (or reuses the existing one, per `privateKey.rotationPolicy`;
   recent releases default to `Always`, a new key on every issuance).
2. It creates a `CertificateRequest` holding a CSR for the requested names.
3. The issuer's controller signs it: locally for `CA` and `SelfSigned` issuers, via the
   ACME protocol, or by calling Vault, a cloud CA, or an external issuer.
4. cert-manager writes the key and the signed chain into the Secret, sets the
   `Certificate`'s `Ready` condition, and computes `status.renewalTime`.

**Renewal** happens at `renewBefore` ahead of expiry, or by default when two thirds of
the lifetime has passed. A 90-day certificate renews 30 days before it expires, so a broken
issuer leaves you a month to notice (l06).

The status fields tell you where it stopped:

```bash
kubectl get certificate,certificaterequest -n NS
kubectl describe certificate NAME -n NS        # conditions and events
kubectl get certificate NAME -n NS -o jsonpath='{.status.notAfter} {.status.renewalTime} {.status.revision}'
```

`cmctl` (cert-manager's CLI) adds `cmctl status certificate NAME` (everything in one view)
and `cmctl renew NAME` (force a re-issue).

### Issuer types

| Issuer | Use | Notes |
|---|---|---|
| `selfSigned` | bootstrap a root CA; throwaway tests | each certificate signs itself; nothing chains |
| `ca` | a private CA whose key is in a Secret | simple; the key is readable by anyone with Secret access in that namespace |
| `acme` | public certificates (Let's Encrypt, Google Trust Services, ...) | HTTP-01 (serve a token over port 80; no wildcards) or DNS-01 (write a TXT record; needs DNS API credentials; wildcards OK) |
| `vault` | Vault's PKI engine signs | the CA key stays in Vault; cert-manager authenticates with a ServiceAccount token |
| external issuers | Google CAS (`GoogleCASClusterIssuer`), AWS Private CA, step-ca, ... | installed separately; the CA key never enters the cluster |

**Issuer vs ClusterIssuer** is a tenancy decision. A ClusterIssuer lets every namespace
request any name the CA will sign, so either restrict what can be requested (an
approver policy, below) or keep high-value CAs as namespaced Issuers.

One rule trips nearly everyone: **a ClusterIssuer looks for its Secrets in the cluster
resource namespace** (by default `cert-manager`, the namespace the controller runs in),
not in the namespace of the Certificate that uses it. A `ca` ClusterIssuer whose CA Secret
is in any other namespace stays not Ready with `secret ... not found`.

### Certificates from Ingress and Gateway

Two ways to get a certificate onto an Ingress:

- **Explicit**: write a `Certificate` whose `secretName` matches the Ingress's
  `tls[].secretName`. Full control over lifetime and key.
- **Annotation ("ingress-shim")**: add `cert-manager.io/cluster-issuer: NAME` (or
  `cert-manager.io/issuer: NAME` for a namespaced Issuer) to the Ingress. cert-manager
  creates a `Certificate` named after the TLS Secret, owned by the Ingress, with the hosts
  from `tls[].hosts`.

Gateway API works the same way with the annotation on the `Gateway` (it reads the
listeners' hostnames and `certificateRefs`); support is enabled with a controller flag in
current releases (check the docs for your version).

The ingress controller watches the Secret and reloads it, usually within seconds. A
workload that reads a certificate file itself must watch it or be restarted.

### Trust distribution

Issuing is half the job. Every client of a privately-issued certificate needs the CA
certificate in its trust store, and that copy has to change when the CA rotates. Options:

- **trust-manager** (a cert-manager project): a cluster-scoped `Bundle` names sources (a
  Secret's `ca.crt`, a ConfigMap, the public default CAs) and a target ConfigMap (or
  Secret) name; trust-manager writes it into every namespace that matches a selector and
  keeps it current. This is the platform answer.
- **`ca.crt` in the issued Secret**: works only for consumers in the same namespace, and
  ties clients to one Secret.
- **Hand-made ConfigMaps or baked-in images**: they go stale at the first CA rotation,
  which is exactly when you need them.

Distribute only certificates: never a Secret containing `tls.key` of a CA.

### Policy: who may request what

Any user who can create a `Certificate` (or annotate an Ingress) can ask a ClusterIssuer
for any name. Controls:

- **approver-policy**: cert-manager's approval step, enforced with
  `CertificateRequestPolicy` objects (allowed DNS name patterns, key types, maximum
  duration, which namespaces may use which issuer). With it installed, the default
  auto-approver is turned off.
- **Admission policy** (Kyverno, Gatekeeper, ValidatingAdmissionPolicy) on `Certificate`
  and Ingress objects ([07/l02](../../07-kubernetes-production/l02-admission-and-policy/)).
- **The CA's own policy**: Google CAS issuance policies and Vault PKI roles restrict names
  at the signer, which holds even if the cluster is compromised.

### Debugging a certificate that never becomes Ready

Follow the chain of objects:

1. `Certificate` conditions: `Issuing` and `Ready`, with reasons. `DoesNotExist` /
   `Issuing certificate as Secret does not exist` just means it is working on it, or
   stuck further down.
2. The latest `CertificateRequest`: `Approved`, `Ready`, and its message.
   `Referenced "Issuer" not found` means the `issuerRef` (name, **kind**, group) points at nothing:
   `kind` defaults to `Issuer`, so a ClusterIssuer needs `kind: ClusterIssuer`.
3. The issuer: `kubectl get clusterissuer NAME -o yaml`, `Ready` condition. For `ca`
   issuers, the Secret must exist in the right namespace with `tls.crt` and `tls.key`.
4. ACME only: the `Order` and `Challenge` objects (HTTP-01 reachability, DNS-01
   propagation, rate limits).
5. The cert-manager controller logs, last.

Then check what is **served**, not just what is stored: `s_client -servername` against the
ingress (l02). A Ready Certificate with an Ingress pointing at a different Secret name
still serves the controller's default certificate.

## Try it

This uses a throwaway k3d cluster so cert-manager's cluster-wide objects never touch
`practice`. The challenge's `setup.sh` builds the same cluster; you can run this after it
and reuse it.

```bash
../lib-m19/course-m19.sh up                  # k3d cluster course-m19 + cert-manager
alias kx='kubectl --context k3d-course-m19'
kx create namespace try-cm
```

(Run from `19-pki-tls-secrets/l04-cert-manager/`.)

**1. A self-signed root, then a CA issuer from it.** Note where the root's Secret goes:

```bash
kx apply -f - <<'EOF'
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata: {name: try-selfsigned}
spec: {selfSigned: {}}
---
apiVersion: cert-manager.io/v1
kind: Certificate
metadata: {name: try-root, namespace: cert-manager}
spec:
  isCA: true
  commonName: Try Root
  secretName: try-root
  privateKey: {algorithm: ECDSA, size: 256}
  issuerRef: {kind: ClusterIssuer, name: try-selfsigned}
---
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata: {name: try-ca}
spec: {ca: {secretName: try-root}}
EOF
kx get clusterissuer
```

**2. A Certificate, and the Secret it produces:**

```bash
kx -n try-cm apply -f - <<'EOF'
apiVersion: cert-manager.io/v1
kind: Certificate
metadata: {name: web}
spec:
  secretName: web-tls
  dnsNames: [web.try.test]
  duration: 24h
  issuerRef: {kind: ClusterIssuer, name: try-ca}
EOF
kx -n try-cm get certificate web -w     # Ready=True within seconds; Ctrl-C
kx -n try-cm get secret web-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -subject -issuer -dates -ext subjectAltName
kx -n try-cm get certificate web -o jsonpath='{.status.renewalTime}{"\n"}'
```

With a 24 h duration and no `renewBefore`, the renewal time is 16 hours after issue.

**3. Break the issuerRef.** Edit the Certificate to drop `kind: ClusterIssuer`, then:

```bash
kx -n try-cm get certificaterequest
kx -n try-cm get certificaterequest -o jsonpath='{range .items[*]}{.metadata.name}: {.status.conditions[?(@.type=="Ready")].message}{"\n"}{end}'
```

The spec changed, so cert-manager starts a new request, and the newest
CertificateRequest isn't Ready: read its condition message for the reason. Put
`kind: ClusterIssuer` back and watch that request complete.

**4. Watch a re-issue.** `cmctl renew web -n try-cm` is the polite way (it sets an
`Issuing` condition on the Certificate). Without `cmctl`, deleting the Secret has the same
visible effect, because the Certificate no longer matches what's stored:

```bash
kx -n try-cm get secret web-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -serial
kx -n try-cm delete secret web-tls
sleep 5
kx -n try-cm get certificate web -o jsonpath='{.status.revision}{"\n"}'
kx -n try-cm get secret web-tls -o jsonpath='{.data.tls\.crt}' | base64 -d | openssl x509 -noout -serial
```

A new serial, and the revision goes up by one. In production, deleting the Secret causes a gap where consumers
have nothing to load; renew instead.

**Clean up:**

```bash
kx delete namespace try-cm
kx delete clusterissuer try-selfsigned try-ca
kx -n cert-manager delete certificate try-root; kx -n cert-manager delete secret try-root
```

Delete the cluster with `../lib-m19/course-m19.sh down` when you're done with this lesson
and l05.

## Common mistakes

- **`issuerRef` without `kind`** when the issuer is a ClusterIssuer: `Referenced "Issuer" not found`.
- **A `ca` ClusterIssuer whose Secret isn't in the cert-manager namespace.**
- **`cert-manager.io/issuer` annotation pointing at a ClusterIssuer** (or the reverse).
- **Ingress `tls.secretName` that doesn't match the Certificate's `secretName`**: the
  controller serves its default certificate and nothing errors.
- **Hand-copied CA bundles in ConfigMaps**: correct until the first rotation.
- **Apps that read the certificate file once** at start: the Secret renews, the pod keeps
  serving the old certificate until it expires (l06).
- **A ClusterIssuer for a high-value CA with no approval policy**: any namespace can mint
  any name.
- **Let's Encrypt production for tests**: rate limits. Use staging, or a CA issuer.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Certificates for the cloud load balancer | Certificate Manager (Google-managed, DNS or load-balancer authorization; certificate maps attached via Gateway annotations) or the older `ManagedCertificate` resource for GKE Ingress. No Secret in the cluster at all | ACM certificates referenced by annotation from the AWS Load Balancer Controller |
| Private CA behind cert-manager | Google CAS issuer (`google-cas-issuer`, authenticates with Workload Identity Federation) | AWS Private CA issuer (`aws-privateca-issuer`, IRSA or Pod Identity) |
| Public ACME CA | Google Trust Services ACME (needs External Account Binding) or Let's Encrypt | Let's Encrypt; ACM for LB certificates |
| DNS-01 solver | Cloud DNS solver with Workload Identity | Route 53 solver with IRSA |

## Check yourself

1. A Certificate references a ClusterIssuer and has been not Ready for an hour. Its
   CertificateRequest says `Referenced "Issuer" not found`. The ClusterIssuer exists and
   is Ready. What is wrong?
2. Where does a `ca` ClusterIssuer look for its CA Secret, and why?
3. With `duration: 2160h` and no `renewBefore`, when does cert-manager renew, and how
   long do you have to fix a broken issuer?
4. The Certificate is Ready, but the browser shows "TRAEFIK DEFAULT CERT". Where do you
   look?
5. What does trust-manager solve that `ca.crt` in the issued Secret doesn't?
6. Why might a platform team keep its production CA as a namespaced Issuer, or put an
   approver policy in front of a ClusterIssuer?

<details>
<summary>Answers</summary>

1. `issuerRef.kind` is missing, so it defaults to `Issuer` and cert-manager looks for a
   namespaced Issuer of that name. Set `kind: ClusterIssuer` (and group
   `cert-manager.io`).
2. In the cluster resource namespace (default `cert-manager`). A ClusterIssuer has no
   namespace of its own, so cert-manager needs one fixed, access-controlled place to read
   its Secrets from.
3. After two thirds of 90 days (60 days), leaving 30 days before expiry to notice and fix
   it.
4. The Ingress's `tls[].secretName` vs the Certificate's `secretName` (and the Secret
   exists in the Ingress's namespace); then the controller's logs for the TLS Secret.
5. Distribution of the CA certificate to every namespace that needs it, kept current
   automatically when the CA rotates, and combinable with the public CAs.
6. Because any namespace can request any name from a ClusterIssuer. A namespaced Issuer,
   or an approver policy, limits who can mint which names.

</details>

## The challenge

[challenge/README.md](challenge/README.md): the shop's certificates have never been
issued. Fix the platform PKI and the team's manifests so both hosts serve certificates
from the platform CA, in-cluster clients trust them, and a forced renewal reaches the
ingress.

## Further reading

- *Production Kubernetes* (Rosso et al.), ch. 6 "Service Routing" (cert-manager with
  Ingress, Issuers and ClusterIssuers, external CAs) and ch. 11 "Building Platform
  Services" (operators like cert-manager: reconcile loops and status conditions).
- *Cloud Native DevOps with Kubernetes*, 2nd ed. (Domingus & Arundel), ch. 9 (Ingress TLS
  with cert-manager and ACME).
- *Networking and Kubernetes* (Strong & Lancey), ch. 5 (Ingress TLS Secrets).
- cert-manager docs: [concepts](https://cert-manager.io/docs/concepts/),
  [CA issuer](https://cert-manager.io/docs/configuration/ca/),
  [ingress annotations](https://cert-manager.io/docs/usage/ingress/),
  [Gateway API](https://cert-manager.io/docs/usage/gateway/),
  [trust-manager](https://cert-manager.io/docs/trust/trust-manager/),
  [approver-policy](https://cert-manager.io/docs/policy/approval/approver-policy/),
  [troubleshooting](https://cert-manager.io/docs/troubleshooting/).
- Google Cloud: [Certificate Manager overview](https://cloud.google.com/certificate-manager/docs/overview),
  [CAS issuer for cert-manager](https://github.com/jetstack/google-cas-issuer).
- AWS: [AWS Private CA issuer](https://github.com/cert-manager/aws-privateca-issuer).
