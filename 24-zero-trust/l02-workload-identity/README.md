# l02 Workload identity: SPIFFE and SPIRE

By the end you can explain what a SPIFFE ID and an SVID are, how SPIRE decides which
workload gets which identity (node attestation, then workload attestation, then
registration entries), register workloads so each gets exactly its own short-lived
identity, and say how that identity becomes mTLS between services.

[19/l03](../../19-pki-tls-secrets/l03-mtls/) covered the TLS mechanics: who verifies whom,
trust anchors, the URI SAN as the identity. This lesson is about where those certificates
come from, and why the answer is the core of the zero-trust identity tier.

## Why it matters on a platform team

Zero trust needs every request to carry a verifiable identity. For people the IdP issues
it; for services, the platform must. The alternatives are shared secrets in config, API
keys in Secrets, or "the call came from the payments subnet", all of which a single
compromise copies or spoofs. A workload identity system gives every service a
cryptographic identity, automatically, with lifetimes short enough that a stolen one goes
stale in an hour. Service meshes, cloud federation (GKE and EKS workload identity) and
cross-cluster trust are all built on this idea, and several on SPIFFE itself.

## Concepts

### SPIFFE: the standard

**SPIFFE** (Secure Production Identity Framework For Everyone) is a set of open standards
for naming and proving workload identity. Three pieces:

- **SPIFFE ID:** a URI, `spiffe://<trust domain>/<path>`. The **trust domain** is the
  identity namespace one authority controls (`zt.example`, `prod.example.com`); the path is
  whatever the issuer decides. A common Kubernetes convention is
  `spiffe://zt.example/ns/<namespace>/sa/<serviceaccount>`, and Istio's own IDs follow the
  same shape (`spiffe://cluster.local/ns/shop/sa/orders`).
- **SVID** (SPIFFE Verifiable Identity Document): the proof. Two kinds:
  - **X.509-SVID:** a certificate whose **only URI SAN** is the SPIFFE ID, signed by the
    trust domain's CA. Used for mTLS. Typically valid for an hour or less.
  - **JWT-SVID:** a signed JWT whose `sub` is the SPIFFE ID and whose `aud` names the
    intended receiver. Used where TLS can't carry identity end to end (through an L7 load
    balancer, in a message queue). Short-lived (minutes) and vulnerable to replay within
    its lifetime, so prefer X.509-SVIDs when you can.
- **Trust bundle:** the CA certificates (and JWT signing keys) for a trust domain. A
  verifier needs the bundle to check an SVID. **Federation** exchanges bundles between
  trust domains so services in two clusters or companies can verify each other.
- **Workload API:** a local, unauthenticated gRPC endpoint (a Unix socket) from which a
  workload fetches its SVIDs and bundles, and receives rotated ones as they're issued. The
  workload presents no secret to get its identity: the caller is identified by *what it
  is*, as below.

### SPIRE: one implementation

**SPIRE** (the SPIFFE Runtime Environment) implements the standards with two components:

```
   SPIRE server (per trust domain)            node
   - signing CA, trust bundle           +-------------------------------+
   - registration entries       <------ | SPIRE agent                   |
   - node attestor plugins     node     |  - node attestation (once)    |
                               attest.  |  - Workload API socket        |
                                        |  - workload attestor plugins  |
                                        |       ^                       |
                                        |       | fetch SVID (no secret)|
                                        |   [ pod ]  [ pod ]            |
                                        +-------------------------------+
```

**1. Node attestation: is this agent on a node we trust?** When an agent starts, it proves
its node to the server with evidence a platform vouches for. On Kubernetes, the `k8s_psat`
attestor sends a *projected ServiceAccount token* bound to an audience; the server checks
it with the Kubernetes TokenReview API and looks up the pod and node it belongs to. On
clouds there are attestors for GCP instance identity tokens and AWS instance identity
documents. The agent gets its own SVID, e.g.
`spiffe://zt.example/spire/agent/k8s_psat/<cluster>/<node uid>`, plus **selectors**
describing the node (`k8s_psat:cluster:course-zt`, `k8s_psat:agent_sa:spire-agent`).

**2. Workload attestation: which workload is calling the socket?** A process connects to
the Workload API. The agent reads the caller's process ID from the socket (the kernel
supplies it; the caller can't lie), finds the container that process belongs to, and asks
the kubelet for that pod. The result is a set of selectors: `k8s:ns:shop`,
`k8s:sa:orders`, `k8s:pod-label:app:orders`, `k8s:container-image:...`. This is why the
agent runs with `hostPID: true`: it must see other containers' processes.

**3. Registration entries: which selectors get which SPIFFE ID?** An entry says "issue
SPIFFE ID X to workloads with **all** of these selectors, running under parent Y". The
**parent ID** is the agent (or a **node alias**: an entry with `-node` that groups agents
by their node selectors, so you don't depend on per-node IDs). A workload gets an SVID for
**every** entry it matches, which is why entries must be specific.

```bash
spire-server entry create \
  -parentID spiffe://zt.example/ns/spire/sa/spire-agent \
  -spiffeID spiffe://zt.example/ns/shop/sa/orders \
  -selector k8s:ns:shop -selector k8s:sa:orders \
  -x509SVIDTTL 3600
```

Selector design is the security decision:

| Selectors | Who gets the identity | Verdict |
|---|---|---|
| `k8s:ns:shop` | every pod in the namespace | too broad: a debug pod becomes "orders" |
| `k8s:sa:orders` | any pod with an SA named `orders`, in any namespace | too broad: anyone who can create a namespace can mint it |
| `k8s:ns:shop` + `k8s:sa:orders` | pods running as that SA in that namespace | right for most cases: ties identity to RBAC on one SA |
| + `k8s:pod-image:<digest>` | only that exact image | strongest; needs updating on every release |

The **SPIRE Controller Manager** automates this on Kubernetes: you write a
`ClusterSPIFFEID` resource (a SPIFFE ID template plus a pod and namespace selector) and it
creates and deletes entries as pods come and go. The mechanism underneath is the same.

**4. Issuance and rotation.** The agent fetches SVIDs for the entries its node is
entitled to, caches them, and serves them over the socket. It rotates them before expiry
(about halfway through the lifetime) and pushes new ones to watching workloads. The server
rotates its CA too, publishing the new one in the bundle before using it.

### From SVID to mTLS

With an X.509-SVID and the bundle, two services do mutual TLS exactly as in
[19/l03](../../19-pki-tls-secrets/l03-mtls/): each presents its SVID, each validates the
other's chain against the trust domain's bundle, and each reads the peer's SPIFFE ID from
the URI SAN to authorize. Three ways to wire it:

- **A SPIFFE library** in the app (go-spiffe, java-spiffe, py-spiffe): it watches the
  Workload API and hot-swaps certificates in its TLS config.
- **A proxy** next to the app (Envoy, using SPIRE's Secret Discovery Service support), so
  the app speaks plain HTTP to localhost.
- **A service mesh** with its own CA (Istio, Linkerd) issuing SPIFFE-format identities
  from the pod's ServiceAccount (l04), or a mesh configured to use SPIRE as its CA.

Whatever the wiring, short lifetimes replace revocation: nothing checks a CRL; a
compromised SVID stops working within the hour, and deleting the entry stops renewal.

### Trust boundaries worth knowing

- **Whoever controls registration controls identity.** Access to `spire-server entry
  create` (or to create `ClusterSPIFFEID` objects) is as sensitive as the CA key.
- **Whoever can run a pod as a ServiceAccount gets that SA's identity.** With
  `ns + sa` selectors, Kubernetes RBAC on `pods/create` and on the SA decides who can
  become `orders`. Admission policy (l04) can tighten it.
- **The node is trusted.** A root compromise of a node gets every identity scheduled on
  it. Short lifetimes bound the damage; node attestation keeps unknown nodes out.
- **The socket is the door.** Mounting the Workload API by hostPath (as this lab does)
  needs the right to create hostPath volumes; production uses the SPIFFE CSI driver, which
  mounts just the socket without that privilege.

### Other workload identity systems, same idea

| System | Identity | Attestation | Credential |
|---|---|---|---|
| Kubernetes ServiceAccount token | `system:serviceaccount:ns:name` | the kubelet requests it for the pod | projected JWT, bound to an audience, expiring |
| GKE Workload Identity Federation | the KSA as a principal in `PROJECT.svc.id.goog` | GKE metadata server checks the pod | short-lived Google access token |
| EKS Pod Identity / IRSA | an IAM role for the pod's SA | EKS agent / OIDC token exchange | short-lived STS credentials |
| Istio / Linkerd | SPIFFE ID from the SA | proxy sends the SA token with its CSR | X.509, about 24 h |

[09/l02](../../09-managed-kubernetes-cloud/l02-workload-identity/) covers the cloud ones;
l06 returns to them.

## Try it

This uses the throwaway cluster `course-zt` (about 2.5 GB of memory; API on
`127.0.0.1:24440` only). The challenge's `setup.sh` creates it; for "Try it", run:

```bash
cd 24-zero-trust/lib-zt
./course-zt.sh up          # k3d cluster + SPIRE 1.17.0 + Istio 1.32.2 (a few minutes the first time)
alias kzt='kubectl --context k3d-course-zt'
alias srv='kubectl --context k3d-course-zt -n spire exec spire-server-0 -c spire-server -- /opt/spire/bin/spire-server'
srv agent list             # one attested agent, ID spiffe://zt.example/spire/agent/k8s_psat/course-zt/...
srv entry show             # the node alias entry cluster.sh created
```

Run a workload that asks for an identity. The pod runs the SPIRE agent binary in "watch"
mode against the node's socket:

```bash
kzt create namespace m24-try
kzt -n m24-try create serviceaccount billing
kzt -n m24-try apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: billing}
spec:
  serviceAccountName: billing
  containers:
    - name: app
      image: ghcr.io/spiffe/spire-agent:1.17.0
      command: ["/opt/spire/bin/spire-agent", "api", "watch", "-socketPath", "/run/spire/sockets/agent.sock"]
      volumeMounts: [{name: spire, mountPath: /run/spire/sockets, readOnly: true}]
  volumes: [{name: spire, hostPath: {path: /run/spire/sockets, type: Directory}}]
EOF
kzt -n m24-try wait --for=condition=Ready pod/billing
kzt -n m24-try exec billing -- /opt/spire/bin/spire-agent api fetch x509 -socketPath /run/spire/sockets/agent.sock
```

`no identity issued`: the agent attested the pod but no entry matches. Register one and
fetch again (the agent picks up new entries within about ten seconds):

```bash
srv entry create -parentID spiffe://zt.example/ns/spire/sa/spire-agent \
  -spiffeID spiffe://zt.example/ns/m24-try/sa/billing \
  -selector k8s:ns:m24-try -selector k8s:sa:billing -x509SVIDTTL 1800
sleep 10
kzt -n m24-try exec billing -- /opt/spire/bin/spire-agent api fetch x509 -socketPath /run/spire/sockets/agent.sock
```

You should see `SPIFFE ID: spiffe://zt.example/ns/m24-try/sa/billing` and a validity of
30 minutes (plus a few seconds: SPIRE backdates `NotBefore` for clock skew). Now a JWT-SVID
for an audience, and its check:

```bash
kzt -n m24-try exec billing -- /opt/spire/bin/spire-agent api fetch jwt -audience ledger \
  -socketPath /run/spire/sockets/agent.sock
TOKEN=$(kzt -n m24-try exec billing -- /opt/spire/bin/spire-agent api fetch jwt -audience ledger \
  -output json -socketPath /run/spire/sockets/agent.sock | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["svids"][0]["svid"])')
kzt -n m24-try exec billing -- /opt/spire/bin/spire-agent api validate jwt -audience ledger \
  -svid "$TOKEN" -socketPath /run/spire/sockets/agent.sock
kzt -n m24-try exec billing -- /opt/spire/bin/spire-agent api validate jwt -audience payments \
  -svid "$TOKEN" -socketPath /run/spire/sockets/agent.sock
```

The first validation prints the SPIFFE ID and claims; the second fails on the audience.
Decode the token's middle part (`cut -d. -f2 <<<"$TOKEN" | base64 -d 2>/dev/null`) and
note `exp` five minutes after `iat`.

**Clean up:** delete the entry and namespace, then the cluster if you're done with
module 24 for now:

```bash
srv entry delete -entryID "$(srv entry show -spiffeID spiffe://zt.example/ns/m24-try/sa/billing | awk '/Entry ID/ {print $4}')"
kzt delete namespace m24-try
./course-zt.sh down
```

## Common mistakes

- **Namespace-only or SA-only selectors**, so a debug pod or a same-named SA in another
  namespace gets a production identity. Use namespace **and** ServiceAccount, at least.
- **Parent IDs copied from another cluster.** Agent IDs embed the cluster name and node
  UID; an entry parented to an agent that doesn't exist issues nothing, silently. Use a
  node alias.
- **Long SVID TTLs "to reduce load".** A 24-hour SVID is a 24-hour credential if stolen.
  Keep X.509-SVIDs at an hour or less and let rotation do its job.
- **Checking only that a certificate chains to the bundle.** Every workload in the trust
  domain chains to it; authorization must check the exact SPIFFE ID.
- **Treating JWT-SVIDs like X.509-SVIDs.** A bearer token can be replayed by whoever
  receives it until it expires; always set and check `aud`, keep them short.
- **The SPIRE server datastore on ephemeral storage** in production: a restart loses every
  entry (this lab does exactly that, on purpose, to stay small).

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Pod identity to cloud APIs | Workload Identity Federation for GKE | EKS Pod Identity, IRSA |
| Workload identity from outside the cloud (on-prem, other clouds, SPIRE) | Workload Identity Federation (OIDC/SAML, X.509 for some sources) trusting your issuer | IAM Roles Anywhere (X.509 from your CA); `AssumeRoleWithWebIdentity` (OIDC) |
| Managed CA for workload certificates | Certificate Authority Service (as SPIRE's upstream CA, or Istio's) | AWS Private CA |
| Managed mesh identity | Cloud Service Mesh (SPIFFE IDs under the fleet's trust domain) | none first-party today; Istio on EKS, VPC Lattice uses IAM instead |

## Check yourself

1. What are a SPIFFE ID, an X.509-SVID and a trust bundle, and who needs each?
2. Walk through how the SPIRE agent decides which SVIDs to hand to a process that connects
   to its socket.
3. A registration entry has selectors `k8s:ns:shop` only. What goes wrong?
4. Why do entries usually use a node alias as their parent rather than an agent's own ID?
5. When would you use a JWT-SVID instead of an X.509-SVID, and what extra risk does it
   carry?
6. Without CRLs, what limits the damage of a stolen SVID, and what stops it being renewed?

<details>
<summary>Answers</summary>

1. The SPIFFE ID is the name (`spiffe://domain/path`); the X.509-SVID is a certificate
   carrying it as the only URI SAN, which the workload presents in mTLS; the trust bundle
   is the trust domain's CA set, which every verifier needs to validate peers' SVIDs.
2. The kernel gives the agent the caller's PID; the agent maps it to a container and asks
   the kubelet for the pod, producing selectors (namespace, SA, labels, image). It returns
   an SVID for every registration entry (under its node's parent or alias) whose selectors
   are all present.
3. Every pod in `shop`, including debug pods and anything else deployed there, gets that
   identity, so authorization by that SPIFFE ID authorizes them all.
4. Agent IDs include the node UID (and cluster name), so they change when nodes are
   replaced; an alias groups every agent that matches node selectors under one stable ID.
5. When the identity must cross something that terminates TLS (an L7 load balancer, a
   queue). It's a bearer token: anyone holding it can replay it to that audience until it
   expires, so audience checks and short lifetimes are essential.
6. Short lifetimes (an hour or less) make it expire soon; deleting the registration entry
   (or the agent's eviction) stops the agent from getting a renewed SVID.

</details>

## The challenge

[challenge/README.md](challenge/README.md): three workloads registered last sprint, and the
pentest found that a debug pod holds the payments identity, orders has none, and reports'
entry points at a cluster that no longer exists.

## Further reading

- *Zero Trust Networks*, 2nd ed. (Rais, Morillo, Gilman & Barth, O'Reilly 2024).
- SPIFFE: [concepts](https://spiffe.io/docs/latest/spiffe-about/spiffe-concepts/),
  [SPIFFE ID standard](https://github.com/spiffe/spiffe/blob/main/standards/SPIFFE-ID.md),
  [X.509-SVID](https://github.com/spiffe/spiffe/blob/main/standards/X509-SVID.md),
  [JWT-SVID](https://github.com/spiffe/spiffe/blob/main/standards/JWT-SVID.md).
- SPIRE: [concepts](https://spiffe.io/docs/latest/spire-about/spire-concepts/),
  [registering workloads](https://spiffe.io/docs/latest/deploying/registering/),
  [k8s_psat node attestor](https://github.com/spiffe/spire/blob/main/doc/plugin_server_nodeattestor_k8s_psat.md),
  [k8s workload attestor](https://github.com/spiffe/spire/blob/main/doc/plugin_agent_workloadattestor_k8s.md).
- NIST [SP 800-207A](https://csrc.nist.gov/pubs/sp/800/207/a/final), section on the
  identity tier and service identities.
- Kubernetes: [ServiceAccount token projection](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/#serviceaccount-token-volume-projection).
