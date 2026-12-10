# l03 Mutual TLS and workload identity

By the end you can say exactly who verifies whom in a mutual-TLS connection and against
which trust anchor, turn a client certificate into an identity and an authorization
decision without the usual holes, and explain what a service mesh automates (and what it
leaves to you).

[l01](../l01-pki-fundamentals/) built the certificates; [l02](../l02-debugging-tls/)
debugged one-way TLS. This lesson adds the second direction.

## Why it matters on a platform team

"Encrypt and authenticate all service-to-service traffic" is a standard control (NIST SP
800-53 SC-8 and SC-23 at most compliance levels; zero-trust designs make it the default).
The platform usually delivers it, either with a mesh or with a certificate issuer plus
library configuration. The failure modes are quiet: a server that asks for a client
certificate but doesn't require one, a trust anchor that accepts every certificate the
company has ever issued, an authorization check on the wrong field. All of them pass a
"we have mTLS" checkbox and fail a pentest.

## Concepts

### One-way TLS, then mutual

In ordinary TLS only the server proves who it is. In **mutual TLS** (mTLS) the server
also asks the client for a certificate (a `CertificateRequest` message, which lists the CA
names it accepts), and the client must prove it holds the matching private key. Then each
side runs the same chain validation from l02, in its own direction:

| | Client checks the server | Server checks the client |
|---|---|---|
| Trust anchor | CAs trusted to issue **server** certificates | CAs trusted to issue **client** identities |
| Name | the SAN must match the host the client asked for | no hostname to match; the server reads an identity out of the certificate |
| Purpose (EKU) | `serverAuth` | `clientAuth` |
| On failure | the client aborts (`verify failed`) | the server sends an alert; the client sees `alert bad certificate`, `unknown ca` or `certificate required` |

The two trust anchors are independent settings and should usually be **different**. The
CA that issues every web server certificate in the company is the wrong anchor for "who
may call the ledger": anything it ever issued with `clientAuth` (and many things were) is
then a valid ledger caller.

### Three settings on the server side

Every TLS server library exposes the same three knobs, under different names:

| Setting | nginx | Go `tls.Config` | Envoy | Python `ssl` |
|---|---|---|---|---|
| ask for a client certificate | `ssl_verify_client optional` | `ClientAuth: tls.VerifyClientCertIfGiven` | `require_client_certificate: false` + validation context | `CERT_OPTIONAL` |
| require it | `ssl_verify_client on` | `tls.RequireAndVerifyClientCert` | `require_client_certificate: true` | `CERT_REQUIRED` |
| which CAs | `ssl_client_certificate` | `ClientCAs` | `validation_context.trusted_ca` | `load_verify_locations()` |

**Optional** means: if the client presents a certificate it must be valid, but a client
that presents nothing gets through the handshake. That's useful during a migration and
dangerous afterwards, because whatever runs next has to notice there was no certificate.
A classic hole is a migration shim that falls back to a header (`X-Client-Name: orders`)
when there's no certificate. The header is attacker-controlled.

### From certificate to identity to decision

A valid certificate proves "the issuing CA vouched for this key and these names". The
server still has to decide **which** name is the identity, and **whether** that identity
is allowed:

- **Use the URI SAN (a SPIFFE ID), not the CN.** The subject CN is free text, often
  duplicated, and not what any modern identity system issues against. A SPIFFE ID such as
  `spiffe://m19.test/ns/shop/sa/orders` is structured: trust domain, then a path the
  issuer controls (namespace and ServiceAccount).
- **Exact match, against an allow list.** `startswith("orders")` admits `orders-canary`,
  `orders-evil` and anyone who can get a certificate whose name begins that way.
- **Exactly one identity per certificate.** A certificate with several URI SANs is
  ambiguous; reject it.
- **Authorization is separate from authentication.** The handshake answers "who is
  this?"; a policy (code, a mesh `AuthorizationPolicy`, OPA) answers "may they do this?".
  Return 403 for a valid identity that isn't allowed; that also tells you the
  authentication half works.
- **Behind a proxy, the identity travels in a header the proxy sets.** Envoy's
  `x-forwarded-client-cert` (XFCC) and similar. The application must trust that header
  only from its own sidecar or proxy, and the proxy must strip any copy the client sent.

### Who issues workload certificates

Every workload needs a key, a certificate with its identity, and renewal before expiry,
without humans. The options, from most to least automated:

| Approach | How a workload gets its certificate | Identity source |
|---|---|---|
| **Service mesh** (Istio, Cloud Service Mesh, Linkerd) | the sidecar or node proxy generates a key, sends a CSR to the mesh CA with the pod's ServiceAccount token, gets a short-lived certificate (often 24 h), renews it, and does the mTLS itself | the Kubernetes ServiceAccount, attested by the token |
| **SPIFFE/SPIRE** | an agent on each node attests the workload (namespace, ServiceAccount, image, labels) and serves certificates over a local Workload API socket; the app or Envoy fetches and renews them | attestation by the node agent |
| **cert-manager** (with its CSI driver or `Certificate` objects) | a `Certificate` per workload, or a CSI volume that requests a fresh certificate per pod; the app reads files and must reload them | whoever may create the `Certificate` (RBAC) |
| **Manual / scripted** | someone runs `openssl` and copies files | whoever ran the script |

The mesh path also removes the application from the picture: the proxy terminates mTLS,
enforces "require a certificate from the mesh CA", and passes the caller's identity to the
app or to an authorization policy. What it doesn't do for you:

- **Strict mode.** Istio starts **permissive**: it accepts both mTLS and plain text so
  workloads can migrate. Until a `PeerAuthentication` sets `STRICT`, a pod outside the
  mesh can call your service in plain text.
- **Authorization.** mTLS everywhere with no `AuthorizationPolicy` means every meshed
  workload can call every other one, now with encryption.
- **Traffic that bypasses the proxy**: host-network pods, init containers, egress to
  services outside the mesh.
- **The CA decision.** The default mesh CA is a self-signed root in a Secret; production
  usually plugs in a managed CA (on GCP, Certificate Authority Service) so the root is
  protected and auditable.

### Rotation and trust bundles

Short-lived workload certificates rotate constantly, which is fine as long as both sides
keep trusting the CA. The hard rotation is the **CA**: to replace a client-identity CA,
servers must trust old and new CAs at the same time (a bundle), clients move to
certificates from the new CA, and only then is the old CA removed. Skip the overlap and
every call fails at once ([06 drill i4](../../06-kubernetes-networking/drills/i4-mtls-after-ca-rotation/)
is exactly that incident).

### Kubernetes' own mTLS

The cluster itself is an mTLS system: kubelets present client certificates to the API
server (CN `system:node:NAME`, O `system:nodes`), the API server presents a client
certificate to kubelets and to etcd, and webhooks are called over TLS with a `caBundle`.
The same rules apply: separate CAs for separate purposes, CN/O as identity (here they map
to RBAC user and groups), and no revocation, so short lifetimes and node certificate
rotation matter.

## Try it

You need OpenSSL and curl. Two CAs: one for servers, one for client identities.

```bash
mkdir -p ~/mtls-try && cd ~/mtls-try
mkca() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$1.key" -out "$1.crt" \
  -subj "/CN=$1" -days 7 -addext 'keyUsage=critical,keyCertSign,cRLSign' 2>/dev/null; }
mkleaf() { # name ca eku san
  openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$1.key" -out "$1.csr" -subj "/CN=$1" 2>/dev/null
  printf 'extendedKeyUsage=%s\nsubjectAltName=%s\n' "$3" "$4" > "$1.ext"
  openssl x509 -req -in "$1.csr" -CA "$2.crt" -CAkey "$2.key" -CAcreateserial -days 1 -extfile "$1.ext" -out "$1.crt" 2>/dev/null; }
mkca server-ca; mkca workload-ca
mkleaf api server-ca serverAuth DNS:api.try.test
mkleaf orders workload-ca clientAuth URI:spiffe://try.test/ns/shop/sa/orders
mkleaf web server-ca 'serverAuth,clientAuth' DNS:web.try.test
```

**1. Optional client auth.** `-verify 1` asks for a certificate but doesn't require one:

```bash
openssl s_server -accept 127.0.0.1:19390 -cert api.crt -key api.key -CAfile workload-ca.crt -verify 1 \
  -verify_return_error -www -quiet &
SRV=$!
curl -sS -o /dev/null -w '%{http_code}\n' --cacert server-ca.crt --resolve api.try.test:19390:127.0.0.1 https://api.try.test:19390/
```

200 with no certificate at all. (`-verify_return_error` makes `s_server` reject a
certificate that fails verification; without it, it logs the error and carries on, which
is exactly the misconfiguration you're learning to spot.) Stop it (`kill $SRV`) and
restart with `-Verify 1` (capital V: required), then repeat: the handshake now fails with `certificate required`.
Add `--cert orders.crt --key orders.key` and it succeeds.

**2. The wrong trust anchor.** Restart the server with `-CAfile server-ca.crt` and
`-Verify 1 -verify_return_error`, and present the web server's certificate as a client:

```bash
curl -sS -o /dev/null -w '%{http_code}\n' --cacert server-ca.crt --resolve api.try.test:19390:127.0.0.1 \
  --cert web.crt --key web.key https://api.try.test:19390/
```

200: a web server's certificate (it has `clientAuth` "just in case") is now a client
credential. Trusting the workload CA instead makes it fail with `unknown ca`.

**3. What the server sees.** `s_server` without `-www` prints the client's certificate
subject; or decode what you sent:

```bash
openssl x509 -in orders.crt -noout -subject -ext subjectAltName,extendedKeyUsage
```

The identity worth authorizing is the URI, not the CN.

**Clean up:** `kill $SRV; cd ~ && rm -rf ~/mtls-try`.

## Common mistakes

- **"Optional" left on after the migration**, so clients without certificates still get
  in (and a header or default identity fills the gap).
- **One CA trusted for both server and client certificates.** Every server certificate
  with `clientAuth` becomes a client credential.
- **Authorizing on the CN, or with a prefix or regex.** Use the URI SAN, exact match.
- **Client side with verification off** ("the server checks us, that's enough"). The
  client then sends its requests, and its own certificate exchange, to whoever answers.
  An attacker in the path gets the requests.
- **Checking the server's chain but not its name.** Any valid company certificate (for
  `reports`) then passes as `ledger`.
- **Istio left in permissive mode**, or STRICT without any `AuthorizationPolicy`.
- **Rotating a client CA without a trust overlap.**

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Managed mesh with mTLS | Cloud Service Mesh (managed Istio); workload certificates from its managed CA or from Certificate Authority Service | Istio on EKS (App Mesh is retired); VPC Lattice for service-to-service auth with IAM (not mTLS) |
| Workload certificates without a mesh | GKE workload identity certificates (managed workload identities, check availability for your cluster version), or cert-manager with the CAS issuer | cert-manager with the AWS Private CA issuer |
| mTLS at the edge load balancer | Application Load Balancer mTLS with a Certificate Manager **trust config** (trust anchors and intermediates) | ALB mutual authentication with a trust store (verify or passthrough mode) |
| Identity format | SPIFFE IDs under the fleet or project trust domain (check the current docs for the exact form) | SPIFFE IDs in Istio; IAM principals in Lattice |

## Check yourself

1. In mTLS, which side checks a hostname, and what does the other side check instead?
2. A server is configured with client auth "optional". What does a client with no
   certificate get, and what does the application then need to do?
3. Why should the CA trusted for client certificates usually differ from the one that
   issues server certificates?
4. Your authorization allows callers whose CN starts with `orders`. List two ways that
   goes wrong.
5. Istio is installed and every pod has a sidecar. Name two things still needed before
   "only orders can call ledger" is true.
6. Why does the client still need to verify the server in mTLS?

<details>
<summary>Answers</summary>

1. The client checks the server's SAN against the host it asked for. The server has no
   name to match; it validates the chain against its client CA, checks `clientAuth`, and
   then reads an identity (the URI SAN) to authorize.
2. It completes the handshake with no peer certificate. The application must treat "no
   certificate" as unauthenticated and refuse; anything that falls back to a header or a
   default identity is a hole.
3. So that a certificate issued for one purpose (a web server) can't satisfy a trust
   decision for another (who may call this API). Separate CAs make that structural.
4. Any `orders-*` name passes (`orders-canary`, `orders-test`); the CN is free text that
   may not be what the issuer validated; it ignores the URI SAN the identity system
   actually issues against.
5. A `PeerAuthentication` in `STRICT` mode (otherwise plain text is accepted), and an
   `AuthorizationPolicy` allowing only orders' identity (otherwise every meshed workload
   may call it).
6. Otherwise anyone who can answer on the server's address (DNS spoofing, a compromised
   node, a misrouted Service) receives the client's requests and data.

</details>

## Practice more

- [06 drill i4](../../06-kubernetes-networking/drills/i4-mtls-after-ca-rotation/): every
  service-to-service call fails after a client CA rotation.

## The challenge

[challenge/README.md](challenge/README.md): the pentest moved money by calling the ledger
with a header and no certificate. Lock ledger down to one workload identity, keep orders
working, and make orders stop trusting whoever answers.

## Further reading

- *Production Kubernetes* (Rosso et al.), ch. 6 "Service Routing" (mesh mTLS, permissive
  vs strict, the CA decision) and ch. 10 "Identity" (SPIFFE/SPIRE, attestation, workload
  identity documents).
- *Networking and Kubernetes* (Strong & Lancey), ch. 5 (service meshes and mTLS).
- *Kubernetes Cookbook*, 2nd ed. (Goasguen et al.), ch. 13 "Service Meshes".
- SPIFFE: [concepts](https://spiffe.io/docs/latest/spiffe-about/spiffe-concepts/),
  [X.509-SVID standard](https://github.com/spiffe/spiffe/blob/main/standards/X509-SVID.md).
- Istio: [mutual TLS migration](https://istio.io/latest/docs/tasks/security/authentication/mtls-migration/),
  [authorization policy](https://istio.io/latest/docs/reference/config/security/authorization-policy/).
- Google Cloud: [Cloud Service Mesh security overview](https://cloud.google.com/service-mesh/docs/security/security-overview),
  [ALB mutual TLS](https://cloud.google.com/load-balancing/docs/mtls).
- AWS: [ALB mutual authentication](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/mutual-authentication.html).
