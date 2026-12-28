# l04 The identity tier: mesh mTLS and authorization by principal

By the end you can turn on mutual TLS for a namespace in Istio and prove plain text is
refused, write `AuthorizationPolicy` that allows callers by their workload identity (not
their namespace, labels or headers), predict how ALLOW and DENY policies combine, and use
admission policy to stop workloads leaving the mesh.

## Why it matters on a platform team

l03's NetworkPolicy can't tell the frontend from a pod wearing its labels. A service mesh
can: every pod gets a certificate for its ServiceAccount, every connection is mutual TLS,
and the receiving proxy knows the caller's identity before the application sees a byte.
That turns "only orders may move money" from a network approximation into a check on a
cryptographic identity, per request, with the method and path in view. Platform teams run
the mesh and its defaults; the authorization policies are where most of the review work
(and most of the mistakes) are.

## Concepts

### Which mesh, and why this lab uses Istio sidecars

| Option | Data plane | Notes for this course |
|---|---|---|
| Istio, sidecar mode | an Envoy proxy in every pod | runs on any conformant cluster, including stock k3d, with no CNI changes; L7 policy everywhere |
| Istio, ambient mode | a per-node `ztunnel` for mTLS and L4 policy, optional per-namespace **waypoint** proxies for L7 | fewer resources, no pod restarts to join; needs the Istio CNI node agent configured for the platform (k3d needs specific settings) |
| Linkerd | a small Rust proxy per pod | simple and fast, policy by identity too; the open-source project ships *edge* releases, and stable releases come from a vendor |
| Cloud Service Mesh (GCP) | managed Istio | the production choice on GKE; same APIs as here |

This lab uses **Istio 1.32 in sidecar mode**: it runs reliably on k3d with nothing but
`istioctl install`, and the security APIs (`PeerAuthentication`, `AuthorizationPolicy`)
are the same ones ambient mode and Cloud Service Mesh use. What you learn transfers; only
where the proxy runs changes.

### How a sidecar mesh gets identities

When a pod in a namespace labelled `istio-injection=enabled` is created, a mutating
webhook adds an init container (which redirects the pod's traffic through the proxy with
iptables) and the `istio-proxy` container (as a Kubernetes native sidecar in recent
Istio). The proxy generates a key, sends a certificate signing request to **istiod** with
the pod's ServiceAccount token, and istiod (the mesh CA) returns a certificate whose URI
SAN is the SPIFFE ID:

```
spiffe://cluster.local/ns/m24-l04/sa/orders
          ^ trust domain  ^ namespace   ^ ServiceAccount
```

Certificates last 24 hours by default and are renewed automatically. In policies you
write the identity without the scheme: `cluster.local/ns/m24-l04/sa/orders`. That's the
**principal**.

Compare l02: SPIRE attests the pod through the kubelet and issues by registration entry;
Istio trusts the ServiceAccount token. Both end with a SPIFFE ID in an X.509 certificate.

### PeerAuthentication: is mTLS required?

`PeerAuthentication` controls what a workload's proxy **accepts**:

| Mode | Accepts |
|---|---|
| `PERMISSIVE` (the default) | mTLS from mesh clients **and** plain text from anything |
| `STRICT` | only mTLS from mesh clients; a plain-text client gets its connection reset |
| `DISABLE` | plain text only |

Permissive exists for migration: you can add sidecars service by service without breaking
callers that don't have one yet. Left in place, it means anything without a sidecar (a pod
in an un-injected namespace, a node process, a debug container) can call your service in
plain text, with no identity at all. Scope: a policy in the root namespace
(`istio-system`) applies mesh-wide, one in a namespace applies to that namespace, one with
a `selector` applies to matching workloads (and can set `portLevelMtls`).

Clients send mTLS automatically to destinations that have a sidecar (**auto mTLS**), so
turning on `STRICT` doesn't need client changes inside the mesh.

### AuthorizationPolicy: who may do what

An `AuthorizationPolicy` selects workloads and has an **action** and **rules**. Each rule
has optional `from` (sources), `to` (operations) and `when` (conditions). Within a rule,
the parts are ANDed; within a list, items are ORed; rules in a policy are ORed.

```yaml
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata: {name: ledger, namespace: shop}
spec:
  selector: {matchLabels: {app: ledger}}
  action: ALLOW
  rules:
    - from: [{source: {principals: ["cluster.local/ns/shop/sa/orders"]}}]
      to:   [{operation: {methods: ["POST"], paths: ["/transfer"]}}]
```

How the proxy decides, for each request to a workload:

1. If any `CUSTOM` policy (an external authorizer) denies, deny.
2. If any `DENY` policy matches, deny.
3. If there are **no** `ALLOW` policies for the workload, allow.
4. If any `ALLOW` policy matches, allow. Otherwise **deny**.

So the first `ALLOW` policy you apply to a workload turns it from allow-all into
default-deny. A denied request gets HTTP **403** `RBAC: access denied` from the receiving
proxy; the application never sees it.

What to match on, from strongest to weakest:

| Field | Comes from | Trust it? |
|---|---|---|
| `source.principals` | the peer certificate, verified in the mTLS handshake | yes: this is the identity |
| `source.namespaces` | the namespace part of the same certificate | coarse: every workload in that namespace |
| `request.auth.principal` / `claims` | a JWT validated by a `RequestAuthentication` | yes, for end-user identity, if the JWT is validated |
| `source.ipBlocks` | the connection's address | no: the network-tier problem again |
| `request.headers[...]` | whatever the client sent | **never** for identity: any caller can set any header |

Two traps:

- **Principals need mTLS.** With `PERMISSIVE`, a plain-text request has no principal; it
  won't match a `principals` rule (good), but it *will* match rules that don't mention the
  source at all, like a `when` on a header.
- **`notPrincipals` / `notNamespaces` in ALLOW rules** quietly admit plain-text callers
  (they have no principal, so "not orders" is true). Prefer positive matches in `ALLOW`,
  and use `DENY` with positive matches for exclusions.

### Admission control as a control point

The mesh enforces policy only on traffic that goes through a proxy. A pod created with
`sidecar.istio.io/inject: "false"`, or with `hostNetwork: true`, has no proxy: it can't be
called under `STRICT` from the mesh, but nothing enforces policy on *its* inbound traffic
either. A copy of the ledger deployed that way is an open ledger. The API server's
admission chain (see [07/l02](../../07-kubernetes-production/l02-admission-and-policy/)) is
where you stop that, before the pod exists:

- Reject pods that opt out of injection or use the host network in mesh namespaces.
- Restrict which ServiceAccounts a pod may run as (whoever can run as `orders` *is*
  orders to the mesh).
- Require images from your registry, signed (Binary Authorization on GKE, l06).

A `ValidatingAdmissionPolicy` (CEL, built into Kubernetes) does the first in a few lines.
Remember its binding's `validationActions`: `Deny` blocks, `Warn` and `Audit` only report.
A policy left in `Audit` after rollout is documentation, not a control.

### Beyond service-to-service

- **End users:** `RequestAuthentication` validates JWTs (issuer, JWKS) at the proxy, and
  `AuthorizationPolicy` can require `request.auth.principal` or specific claims. This is
  how the user's identity travels with the request through the services, so the ledger
  can check both "which service" and "on behalf of whom".
- **Egress:** an egress gateway with policy gives outbound traffic an identity-aware choke
  point.
- **Observability:** every proxy reports source and destination principals in its
  metrics and access logs: a live map of who actually calls whom (tenet 7).

## Try it

On `course-zt` (`../lib-zt/course-zt.sh up`, if it isn't running):

```bash
alias kzt='kubectl --context k3d-course-zt'
ISTIOCTL=24-zero-trust/lib-zt/.cache/istioctl-1.32.2      # from the repo root; downloaded by course-zt.sh
kzt create namespace m24-try && kzt label namespace m24-try istio-injection=enabled
kzt create namespace m24-try-out
kzt -n m24-try create serviceaccount alpha
kzt -n m24-try create serviceaccount beta
kzt -n m24-try apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: server, labels: {app: server}}
spec:
  containers:
    - name: web
      image: busybox:1.36.1
      command: ["sh", "-c", "mkdir -p /www && echo hello > /www/index.html && exec httpd -f -p 8080 -h /www"]
      ports: [{containerPort: 8080}]
---
apiVersion: v1
kind: Service
metadata: {name: server}
spec:
  selector: {app: server}
  ports: [{name: http, port: 80, targetPort: 8080}]
---
apiVersion: v1
kind: Pod
metadata: {name: alpha}
spec:
  serviceAccountName: alpha
  containers: [{name: c, image: "busybox:1.36.1", command: ["sleep", "3600"]}]
---
apiVersion: v1
kind: Pod
metadata: {name: beta}
spec:
  serviceAccountName: beta
  containers: [{name: c, image: "busybox:1.36.1", command: ["sleep", "3600"]}]
EOF
kzt -n m24-try-out run outsider --image=busybox:1.36.1 --command -- sleep 3600
kzt -n m24-try wait --for=condition=Ready pod --all --timeout=180s
kzt -n m24-try-out wait --for=condition=Ready pod/outsider --timeout=90s
```

Look at a workload's certificate (the proxy's admin API, through `istioctl`):

```bash
$ISTIOCTL --context k3d-course-zt -n m24-try proxy-config secret alpha -o json \
  | jq -r '.dynamicActiveSecrets[] | select(.name == "default") | .secret.tlsCertificate.certificateChain.inlineBytes' \
  | base64 -d | openssl x509 -noout -ext subjectAltName -dates
```

`URI:spiffe://cluster.local/ns/m24-try/sa/alpha`, valid for 24 hours. Now call the server
from inside the mesh and from outside:

```bash
for p in alpha beta; do kzt -n m24-try exec $p -c c -- wget -qO- -T 5 http://server.m24-try/; done
kzt -n m24-try-out exec outsider -- wget -qO- -T 5 http://server.m24-try/
```

All three print `hello`: permissive mode accepts plain text from the outsider. Require
mTLS and allow only alpha:

```bash
kzt -n m24-try apply -f - <<'EOF'
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata: {name: default}
spec:
  mtls: {mode: STRICT}
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata: {name: server}
spec:
  selector: {matchLabels: {app: server}}
  action: ALLOW
  rules:
    - from: [{source: {principals: ["cluster.local/ns/m24-try/sa/alpha"]}}]
EOF
sleep 5
for p in alpha beta; do kzt -n m24-try exec $p -c c -- wget -qO- -T 5 http://server.m24-try/; done
kzt -n m24-try-out exec outsider -- wget -qO- -T 5 http://server.m24-try/
```

alpha: `hello`. beta: `server returned error: HTTP/1.1 403 Forbidden`, from beta's
identity. outsider: `Connection reset by peer`: no certificate, no conversation.

**Clean up:** `kzt delete namespace m24-try m24-try-out` (and `../lib-zt/course-zt.sh down`
when you're done with the module).

## Common mistakes

- **Leaving `PERMISSIVE` on** after every workload has a sidecar.
- **Authorizing by namespace** when you meant one service: every workload in that namespace
  (including the next debug pod) gets in.
- **Authorizing by a header** (`x-caller`, `x-user`) the client sets. Headers are input,
  not identity.
- **An ALLOW policy that matches more than you think:** a rule with only `to` and no
  `from` allows every caller for those paths, including plain text in permissive mode.
- **Forgetting that the first ALLOW policy makes the workload default-deny,** and breaking
  health checks or other callers on rollout. Roll out with `action: AUDIT` or a dry-run
  annotation first, and read the proxy logs.
- **No guardrail against leaving the mesh:** an `inject: "false"` pod in a mesh namespace
  runs with no policy in front of it.
- **Admission policy in `Audit` forever.**

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Managed mesh, mTLS, policy by identity | Cloud Service Mesh (Istio APIs; managed CA or Certificate Authority Service) | Istio or Linkerd on EKS (App Mesh is retired); VPC Lattice auth policies with IAM principals for service-to-service |
| Admission policy | GKE supports ValidatingAdmissionPolicy; Policy Controller (Gatekeeper-based) | ValidatingAdmissionPolicy on EKS; Gatekeeper or Kyverno |
| End-user identity at the edge | IAP in front of the load balancer (l05) | Verified Access; ALB OIDC authentication |

## Check yourself

1. In Istio, where does a pod's identity come from, and what does the certificate contain?
2. What does `PERMISSIVE` accept that `STRICT` doesn't, and why is it the default?
3. A workload has one ALLOW policy that allows `GET /health` from anyone. What happens to
   a `GET /orders` from an allowed service?
4. Why is `when: request.headers[x-caller]` never a way to identify a service?
5. Why does a pod with `sidecar.istio.io/inject: "false"` in a mesh namespace matter, even
   under `STRICT`?
6. An outsider without a sidecar calls a `STRICT` workload. What does it see, and what
   does a meshed caller that isn't allowed see?

<details>
<summary>Answers</summary>

1. The proxy sends a CSR to istiod authenticated with the pod's ServiceAccount token;
   istiod issues a short-lived certificate whose URI SAN is
   `spiffe://<trust domain>/ns/<namespace>/sa/<serviceaccount>`.
2. Plain-text connections from clients without a sidecar. It's the default so you can
   migrate service by service without breaking callers that aren't in the mesh yet.
3. 403: once any ALLOW policy applies, requests that match none of its rules are denied.
4. Any client can set any header, including one outside the mesh in permissive mode; the
   proxy doesn't verify it. Identity has to come from the mTLS certificate (or a validated
   JWT).
5. It has no proxy, so nothing enforces mTLS or authorization on its inbound traffic; a
   service deployed that way is reachable by anything the network allows, with no
   identity check.
6. The outsider's connection is reset during the handshake (no HTTP response). The meshed
   caller completes mTLS and gets HTTP 403 `RBAC: access denied` from the server's proxy.

</details>

## The challenge

[challenge/README.md](challenge/README.md): the pentest moved money from outside the mesh
with one header, the web tier reads balances, and the guardrail against leaving the mesh
was never switched on.

## Further reading

- *Zero Trust Networks*, 2nd ed. (Rais, Morillo, Gilman & Barth, O'Reilly 2024).
- Istio: [security concepts](https://istio.io/latest/docs/concepts/security/),
  [PeerAuthentication](https://istio.io/latest/docs/reference/config/security/peer_authentication/),
  [AuthorizationPolicy](https://istio.io/latest/docs/reference/config/security/authorization-policy/),
  [ambient mode overview](https://istio.io/latest/docs/ambient/overview/).
- Linkerd: [authorization policy](https://linkerd.io/2/features/server-policy/).
- Kubernetes: [ValidatingAdmissionPolicy](https://kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/).
- NIST [SP 800-207A](https://csrc.nist.gov/pubs/sp/800/207/a/final): service mesh as the
  identity tier's enforcement point.
- Google Cloud: [Cloud Service Mesh security](https://cloud.google.com/service-mesh/docs/security/security-overview).
