# l05 Ingress, Gateway API and service mesh

By the end you can route HTTP traffic into a cluster by hostname and path with TLS, explain
what the ingress controller does with your Ingress object, write the same routing as Gateway
API resources, and say when a service mesh is worth its cost.

## Why it matters on a platform team

Every team's app reaches users through the same front door, and the platform team owns it.
Most "the site is down for one path" or "the browser says the certificate is wrong" tickets
are an Ingress or route that the controller rejected or read differently from what its
author meant. The industry is also moving from Ingress to Gateway API, so expect to review,
write and migrate both.

## Concepts

### Getting HTTP into a cluster: the options

A Service of `type: LoadBalancer` gives one app its own external L4 (TCP/UDP) load balancer.
That works, but each one is a separate cloud load balancer with its own address and bill, and
it knows nothing about HTTP: no hostnames, no paths, no TLS termination.

**Layer 7 (L7)** routing means looking inside the HTTP request (the `Host` header, the path,
other headers) to choose a backend. In Kubernetes there are two APIs for describing it:

- **Ingress** (`networking.k8s.io/v1`): the original, small API. Hosts, paths, TLS. Stable,
  everywhere, and **frozen**: no new features will be added to it.
- **Gateway API** (`gateway.networking.k8s.io/v1`): the successor. More expressive (header
  matching, traffic weights, redirects, rewrites, non-HTTP protocols) and designed around
  separate roles for the platform team and app teams.

Both are only *descriptions*. Nothing happens until a **controller** reads them.

### The ingress controller

An **ingress controller** is a program (usually a reverse proxy plus a control loop) that
watches Ingress objects, Services and EndpointSlices, and configures a proxy to match.
Examples: Traefik, HAProxy Ingress, Contour and Emissary (Envoy-based), and the cloud
controllers that program a cloud load balancer instead of a proxy in the cluster (GKE's
built-in controller, the AWS Load Balancer Controller). The community **ingress-nginx**
controller, once the most common, was retired by Kubernetes SIG Network: its last
best-effort maintenance ended in March 2026, so treat it as something to migrate off.

k3s, and so k3d, ships **Traefik** as its default controller, installed in `kube-system`
with a `LoadBalancer` Service. On a laptop, k3s's built-in service load balancer ("klipper")
exposes that Service on the node addresses; k3d can also publish ports from its own
load-balancer container if you created the cluster with `-p "8080:80@loadbalancer"`.

What happens for one request, on an in-cluster controller like Traefik:

1. The client resolves `shop.example.com` to the load balancer's address and connects.
2. For HTTPS, the client sends the hostname in the TLS handshake as **SNI** (Server Name
   Indication). The proxy uses SNI to pick which certificate to present, then terminates TLS.
3. The proxy reads the HTTP request, matches `Host` and path against the routes it built from
   every Ingress, and picks a backend Service.
4. Most controllers do **not** send traffic to the Service's ClusterIP. They read the
   Service's EndpointSlices and connect straight to a ready pod IP and the Service's
   `targetPort`. That's how they do per-request load balancing, retries and sticky sessions.

### The Ingress object

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: shop
  namespace: shop
spec:
  ingressClassName: traefik          # which controller owns this Ingress
  tls:
    - hosts: [shop.example.com]
      secretName: shop-example-tls   # Secret in the SAME namespace
  defaultBackend:                    # optional: anything no rule matches
    service: {name: not-found, port: {number: 80}}
  rules:
    - host: shop.example.com
      http:
        paths:
          - path: /api
            pathType: Prefix
            backend:
              service: {name: catalog-api, port: {number: 80}}
          - path: /
            pathType: Prefix
            backend:
              service: {name: storefront, port: {name: http}}
```

Points that matter:

- **`ingressClassName`** picks the controller. A cluster can run several (one public, one
  internal). An `IngressClass` object can be marked default. What happens to an Ingress with
  no class and no default depends on each controller (some adopt it, most ignore it), and
  nothing reports an error either way. Always set the class.
- **`host`** matches the `Host` header exactly, or a single-label wildcard such as
  `*.example.com` (which matches `a.example.com` but not `example.com` or `a.b.example.com`).
  A rule with no host matches every host.
- **`pathType`**:
  - `Exact`: the path must equal the string, case-sensitive. `/api` matches `/api`, not
    `/api/` or `/api/items`.
  - `Prefix`: matches by **path elements** split on `/`. `/api` matches `/api`, `/api/` and
    `/api/items`, but per the spec not `/apiary`.
  - `ImplementationSpecific`: whatever the controller decides. Avoid it.
- When several paths match, the spec says the longest matching path wins, and `Exact` beats
  `Prefix` for the same length. **Controllers don't all follow this to the letter**, so test
  the edge cases with `curl` on the controller you actually run. Traefik, for example, treats
  `Prefix` as a plain string prefix, so `/api` also catches `/apiary`.
- **The backend port is the Service's `port`**, by number or name, not the container port.
  Naming a port the Service doesn't expose is a classic mistake: the object is accepted,
  and the controller logs an error and skips that route.
- The Ingress **does not rewrite the path**. A request for `/api/items` arrives at the
  backend as `/api/items`. If the app expects `/items`, you need a controller-specific
  rewrite (a Traefik Middleware, an annotation) or Gateway API's `URLRewrite` filter.

### TLS termination with a Secret

The `tls` section says: for these hostnames, present the certificate in this Secret. The
Secret has `type: kubernetes.io/tls` and two keys, `tls.crt` (the certificate, followed by
any intermediate CA certificates) and `tls.key` (the private key):

```bash
kubectl -n shop create secret tls shop-example-tls --cert=shop.crt --key=shop.key
```

The Secret must be in the Ingress's namespace. If it's missing or invalid, the Ingress is
still accepted; the controller logs an error and serves its **default certificate** instead.
On Traefik that's a self-signed certificate with the subject `CN=TRAEFIK DEFAULT CERT`.
Clients then fail with "self-signed certificate" or a hostname mismatch, which looks like a
certificate problem but is really a missing-object problem.

The certificate's **Subject Alternative Name (SAN)** list must contain every hostname it
serves; clients ignore the CN. In production, **cert-manager** usually issues and renews
these Secrets from an ACME CA or an internal CA, and on clouds you can instead terminate TLS
on the cloud load balancer with a managed certificate.

### Gateway API: the model

Gateway API splits what an Ingress mixes together into objects owned by different people:

| Resource | Owned by | Says |
|---|---|---|
| **GatewayClass** (cluster-scoped) | the infrastructure provider | "this controller implements Gateways of this kind" (like `IngressClass`) |
| **Gateway** | the platform / cluster operator | "listen on these ports and hostnames, with these certificates, and accept routes from these namespaces" |
| **HTTPRoute** (also GRPCRoute, TLSRoute, TCPRoute) | the app team | "for these hostnames, send requests that match X to backend Y" |
| **ReferenceGrant** | the owner of the target namespace | "objects in namespace A may refer to my Secret or Service" |

A shared Gateway, owned by the platform team:

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: shared-web
  namespace: platform-gateways
spec:
  gatewayClassName: example-class
  listeners:
    - name: https
      protocol: HTTPS
      port: 443
      hostname: "*.example.com"
      tls:
        mode: Terminate
        certificateRefs:
          - name: wildcard-example-tls
      allowedRoutes:
        namespaces:
          from: Selector
          selector:
            matchLabels:
              gateway-access: "true"
```

And a route an app team writes in its own namespace (which carries the
`gateway-access: "true"` label):

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: catalog
  namespace: catalog
spec:
  parentRefs:
    - name: shared-web
      namespace: platform-gateways
      sectionName: https
  hostnames: ["api.example.com"]
  rules:
    - matches:                         # testers opt in to v2 with a header
        - path: {type: PathPrefix, value: /}
          headers:
            - name: x-canary
              value: "true"
      backendRefs:
        - {name: catalog-v2, port: 80}
    - matches:                         # everyone else: a 90/10 split
        - path: {type: PathPrefix, value: /}
      backendRefs:
        - {name: catalog-v1, port: 80, weight: 90}
        - {name: catalog-v2, port: 80, weight: 10}
```

What this buys you over Ingress:

- **Roles.** The app team can change its routes without being able to change the listener,
  the certificate or which namespaces may attach. The platform team controls the front door
  without editing every team's routing.
- **Expressive matching in the standard,** not in annotations: headers, query parameters,
  methods, weights, and filters (`RequestHeaderModifier`, `RequestRedirect`, `URLRewrite`,
  `RequestMirror`). Ingress needs controller-specific annotations for all of these, so
  Ingress YAML is rarely portable.
- **Status you can read.** Each route records, per parent Gateway, conditions such as
  `Accepted` (the Gateway took it) and `ResolvedRefs` (every backend and Secret exists). A
  Gateway reports `Programmed` when the data plane is configured. Ingress has almost no
  status, which is why its failures are found in controller logs.
- **Cross-namespace references are explicit.** A route can't point at a Service in another
  namespace, and a Gateway can't use another namespace's Secret, unless that namespace
  publishes a `ReferenceGrant`.
- **One API for north-south and east-west.** The GAMMA work lets meshes use HTTPRoute for
  traffic between services (a route whose parent is a Service instead of a Gateway).

The Gateway API CRDs are installed separately from Kubernetes (k3s bundles them; check with
`kubectl get crd | grep gateway.networking`). Having the CRDs isn't the same as having an
implementation: on a stock k3d cluster Traefik's Gateway provider is turned off, so a
Gateway you create there stays unprogrammed. Turning it on means changing Traefik's
cluster-wide configuration, which on a shared cluster is the platform team's call.

### Service mesh, in brief

A **service mesh** puts a proxy in the path of traffic *between* services (east-west) and
drives all those proxies from a control plane. What you get without changing app code:

- **mTLS everywhere.** Each workload gets a certificate for its identity (usually derived
  from its ServiceAccount). Traffic is encrypted and both sides are authenticated, so you
  can write authorization rules like "only `orders` may call `payments` `POST /charge`".
- **Uniform telemetry.** Request rate, error rate and latency for every service pair, plus
  trace propagation.
- **Traffic control.** Retries, timeouts, circuit breaking, canary splits and mirroring.

Two data-plane designs:

- **Sidecar**: a proxy container injected into every pod (Istio's classic mode with Envoy,
  Linkerd with its own Rust proxy). Full L7 features per pod, at the cost of CPU and memory
  per pod, an extra hop on both ends of every call, and pod restarts to upgrade the proxy.
- **Ambient / sidecar-less**: Istio's ambient mode runs a per-node L4 proxy (ztunnel) that
  does mTLS and L4 policy, and adds optional per-namespace "waypoint" L7 proxies only where
  you need L7 features. Cilium offers a similar per-node model with eBPF. Cheaper to run and
  upgrade; L7 features cost an extra hop through the waypoint.

**When is it worth it?** When you need mTLS between services for compliance or zero-trust
requirements and can't get it more cheaply, or when you have many teams and need consistent
traffic policy and telemetry without each team building it. It is **not** worth it for a
handful of services that only need TLS at the edge and good app metrics. A mesh is another
distributed system to upgrade, debug and page on: every network problem now has one more
layer that might be the cause.

## Try it

Use a scratch namespace on the k3d `practice` cluster.

```bash
kubectl config use-context k3d-practice
kubectl create namespace l05-try
kubectl config set-context --current --namespace l05-try

for c in blue green; do
  kubectl create deployment $c --image=nginx:1.27-alpine
  kubectl expose deployment $c --port 80
done
kubectl rollout status deploy/blue && kubectl rollout status deploy/green

# Give each one a page that names it, plus a /shop/ page.
for c in blue green; do
  kubectl exec deploy/$c -- sh -c "echo $c > /usr/share/nginx/html/index.html; mkdir -p /usr/share/nginx/html/shop; echo $c-shop > /usr/share/nginx/html/shop/index.html"
done
```

**1. Host and path routing.** `kubectl create ingress` writes the YAML for you; a path ending
in `*` becomes `pathType: Prefix`, anything else `Exact`.

```bash
kubectl create ingress colours --class=traefik \
  --rule="blue.example.test/*=blue:80" \
  --rule="green.example.test/*=green:80" \
  --rule="www.example.test/shop*=green:80" \
  --rule="www.example.test/*=blue:80"
kubectl get ingress colours -o yaml
```

Reach Traefik with a port-forward to its Service (this works whether or not your k3d load
balancer publishes ports), and pin each hostname to it with `curl --resolve`:

```bash
kubectl -n kube-system port-forward svc/traefik 8080:80 8443:443 >/dev/null &
curl -s --resolve blue.example.test:8080:127.0.0.1 http://blue.example.test:8080/     # blue
curl -s --resolve green.example.test:8080:127.0.0.1 http://green.example.test:8080/   # green
curl -s -H 'Host: www.example.test' http://127.0.0.1:8080/shop/                       # green-shop
curl -s -H 'Host: www.example.test' http://127.0.0.1:8080/                            # blue
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: nobody.example.test' http://127.0.0.1:8080/   # 404
```

`--resolve host:port:address` makes curl connect to `address` while using `host` everywhere
else: in the `Host` header and, for HTTPS, in SNI. `-H 'Host: ...'` only changes the header,
which is enough for plain HTTP but not for TLS.

**2. TLS: first see the default certificate, then fix it.**

```bash
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -keyout tls.key -out tls.crt \
  -subj "/CN=blue.example.test" -addext "subjectAltName=DNS:blue.example.test,DNS:green.example.test"

openssl s_client -connect 127.0.0.1:8443 -servername blue.example.test </dev/null 2>/dev/null \
  | openssl x509 -noout -subject
# subject=CN = TRAEFIK DEFAULT CERT

kubectl create secret tls colours-tls --cert=tls.crt --key=tls.key
kubectl patch ingress colours --type=merge \
  -p '{"spec":{"tls":[{"hosts":["blue.example.test","green.example.test"],"secretName":"colours-tls"}]}}'

openssl s_client -connect 127.0.0.1:8443 -servername blue.example.test </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -ext subjectAltName
curl -s --cacert tls.crt --resolve green.example.test:8443:127.0.0.1 https://green.example.test:8443/   # green
```

**3. Read the controller's side of the story.** Ingress has little status, so the
controller's log is where rejected configuration shows up:

```bash
kubectl -n kube-system logs deploy/traefik --since=10m | grep l05-try
```

Try breaking it: point a rule at `blue:8080` (a port the Service doesn't have), or rename
the Secret in the Ingress, and read what Traefik logs.

**4. Gateway API objects without an implementation.** Save the Gateway and HTTPRoute from
Concepts into `gw.yaml` (change every namespace in it, including the route's `parentRefs`,
to `l05-try`) and ask the API server to
validate them without storing anything:

```bash
kubectl apply --dry-run=server -f gw.yaml
```

The CRDs accept them. Nothing would program them on a stock k3d cluster; on GKE the same
objects with a GKE `gatewayClassName` produce a Google Cloud load balancer.

**Clean up:**

```bash
kill %1
kubectl config set-context --current --namespace default
kubectl delete namespace l05-try
```

## Common mistakes

- **Missing or misnamed TLS Secret.** The browser shows a self-signed or wrong-name
  certificate (`curl: (60) SSL certificate problem: self-signed certificate`, or
  `no alternative certificate subject name matches target host name`). The controller log
  says the Secret doesn't exist. The Secret must be in the Ingress's namespace.
- **Backend port that the Service doesn't expose.** Using the container port (8080) where
  the Service port (80) belongs. The object is accepted; Traefik logs
  `Cannot create service ... service port not found` and the route never appears. Clients
  get a 404, or another route's backend.
- **`Exact` where `Prefix` was meant.** `/api` with `Exact` doesn't cover `/api/items`, so
  those requests fall through to the next rule, often the catch-all `/`, and return the
  wrong app's page with a 200 or 404.
- **No `ingressClassName`** on a cluster with no default class, or with two defaults: the
  Ingress may be ignored, or picked up by a controller you didn't intend, and nothing
  reports an error.
- **Testing TLS with `-H 'Host: ...'`.** The header changes but SNI doesn't, so the proxy
  presents the default certificate. Use `--resolve`, or `openssl s_client -servername`.
- **Expecting path rewriting.** The backend receives the full original path.
- **Relying on annotations for portability.** Ingress annotations are controller-specific;
  moving from one controller to another means rewriting them all. Gateway API puts most of
  them in the standard.

## AWS ↔ GCP

| | AWS (EKS) | GCP (GKE) |
|---|---|---|
| Cloud L7 controller | AWS Load Balancer Controller: an Ingress with class `alb` becomes an Application Load Balancer; recent versions also implement Gateway API | built-in GKE Ingress controller (classes `gce`, `gce-internal`) creates an Application Load Balancer; the GKE Gateway controller is the recommended path |
| Gateway classes | provided by the controller you install | `gke-l7-global-external-managed`, `gke-l7-regional-external-managed`, `gke-l7-rilb` (internal), and multi-cluster `-mc` variants |
| Sending traffic to pods directly | target type `ip` (pod IPs in target groups) vs `instance` (NodePorts) | container-native load balancing with NEGs (network endpoint groups of pod IPs) |
| Managed certificates | AWS Certificate Manager, referenced by annotation or listener config | Google-managed certificates / Certificate Manager |
| Managed mesh | (App Mesh is discontinued) self-managed Istio or Linkerd, or VPC Lattice for service-to-service | Cloud Service Mesh (managed Istio) |

[l07](../l07-cloud-networking/) covers the cloud load-balancer side in depth.

## Check yourself

1. An Ingress is accepted by the API server, but requests for its host return 404. Name
   three things to check, and where each one's evidence is.
2. Rules: `/api` (Exact) to `api`, `/` (Prefix) to `web`. Which backend gets `/api/items`
   on a spec-conformant controller, and why?
3. Your browser shows a certificate for `TRAEFIK DEFAULT CERT` on one hostname. What is the
   most likely cause, and how do you confirm it?
4. Why does `curl -H 'Host: shop.example.com' https://<lb-ip>/` not prove the shop's TLS
   setup works, while `curl --resolve shop.example.com:443:<lb-ip> https://shop.example.com/`
   does?
5. In Gateway API, which object does the platform team own and which does the app team own?
   What stops an app team from attaching a route to a Gateway the platform team didn't mean
   to share with them?
6. Give one strong reason to adopt a service mesh and one reason not to.

<details>
<summary>Answers</summary>

1. The class: does `ingressClassName` name a controller that is running (`kubectl get
   ingressclass`)? The controller's view: its logs for errors about this Ingress (missing
   Service, port not found, missing Secret). The backend: does the Service have ready
   endpoints (`kubectl get endpointslices -l kubernetes.io/service-name=...`)? Also check
   that the request's `Host` matches the rule's host exactly.
2. `web`. `Exact` `/api` matches only `/api`. `/api/items` doesn't match it, so the longest
   matching rule is the `/` Prefix.
3. The Secret named in `spec.tls` is missing, in another namespace, or invalid, so the
   controller falls back to its default certificate. Confirm with `kubectl get secret` in
   the Ingress's namespace and the controller's log; check that the SNI you send is one of
   the hosts listed under `tls`.
4. `-H` changes only the HTTP header. The TLS handshake sends SNI from the URL's host (here
   an IP, so no SNI), so the proxy picks its default certificate and curl checks the
   certificate against the IP. `--resolve` keeps the hostname in the URL, so SNI, the
   certificate check and the `Host` header all use it.
5. The platform team owns the Gateway (listeners, certificates, `allowedRoutes`), the app
   team owns HTTPRoutes. `allowedRoutes.namespaces` on each listener (Same, All, or a
   Selector on namespace labels) decides which namespaces may attach; a route from any
   other namespace is not `Accepted`.
6. For: authenticated, encrypted service-to-service traffic (mTLS) with identity-based
   authorization, without changing every app. Against: it's a significant operational
   system (upgrades, certificate rotation, extra hops, more places for failures) that
   small or simple estates don't need.

</details>

## The challenge

[challenge/README.md](challenge/README.md): two apps, two hostnames, one Ingress merged with
faults. Make every route land on the right app over HTTPS with the issued certificate,
without touching the shared Traefik.

## Further reading

- *Networking and Kubernetes* (Strong & Lancey), ch. 5 "Kubernetes Networking Abstractions"
  (Services, Ingress, service meshes).
- *Core Kubernetes* (Vyas & Love), ch. 6 "Troubleshooting large-scale network errors"
  (Ingress and Gateway in the debugging path).
- Ingress: <https://kubernetes.io/docs/concepts/services-networking/ingress/>
- Ingress controllers: <https://kubernetes.io/docs/concepts/services-networking/ingress-controllers/>
- TLS Secrets: <https://kubernetes.io/docs/concepts/configuration/secret/#tls-secrets>
- Gateway API overview and role model: <https://gateway-api.sigs.k8s.io/docs/>
- HTTPRoute reference and traffic splitting:
  <https://gateway-api.sigs.k8s.io/guides/http-routing/> and
  <https://gateway-api.sigs.k8s.io/guides/traffic-splitting/>
- Migrating from Ingress: <https://gateway-api.sigs.k8s.io/guides/getting-started/migrating-from-ingress/>
- Traefik Kubernetes Ingress provider: <https://doc.traefik.io/traefik/providers/kubernetes-ingress/>
- GKE Gateway controller: <https://cloud.google.com/kubernetes-engine/docs/concepts/gateway-api>
- AWS Load Balancer Controller: <https://kubernetes-sigs.github.io/aws-load-balancer-controller/>
- Istio ambient mode: <https://istio.io/latest/docs/ambient/overview/>
- Linkerd: <https://linkerd.io/2/overview/>
