# l03 GKE networking and load balancers in practice

By the end you can configure how people and pipelines reach a GKE control plane, give private
nodes their egress, expose services through the GKE Gateway controller with container-native
load balancing, make the load balancer's health checks pass (policy, firewall, NetworkPolicy),
choose internal versus external and single- versus multi-cluster, and say what the EKS
equivalent of each piece is.

## Why it matters on a platform team

The platform team runs the shared Gateways, the firewall rules, the NAT and the control-plane
access policy; app teams attach routes and policies to them. Most load-balancer incidents
are at that boundary: a route the Gateway won't accept, a health check that probes the wrong
path, a firewall or NetworkPolicy that drops Google's probers. Each shows up as a 404 or a
502 while the pods are perfectly healthy, which is why people waste hours on them.

[06 l07](../../06-kubernetes-networking/l07-cloud-networking/) covered the address plan
(VPC-native ranges, IP math, private nodes, Cloud NAT, Shared VPC, how LBs reach pods), and
[06 l05](../../06-kubernetes-networking/l05-ingress-gateway-api/) the Gateway API model. This
lesson is the GKE implementation on top of both.

## Concepts

### VPC-native in practice

Every modern GKE cluster is VPC-native: pods get addresses from a secondary range on the
subnet, so load balancers, firewall rules and peered networks can address pods directly (l07
has the sizing rules). In day-to-day work this shows up as:

- **Firewall rules and NetworkPolicies that name pod ranges and pod ports**, because load
  balancer traffic arrives at the pod, not the node.
- **Node pools with their own pod ranges** (additional pod ranges) when the first range runs
  out; every firewall rule and peer that lists pod ranges must learn the new one.
- **Pod IPs in flow logs and in Cloud NAT logs**, which makes per-workload debugging possible.

### Reaching the control plane

How people, CI and tools reach the Kubernetes API is a security decision the platform owns.
GKE offers two kinds of control-plane endpoint (see "network isolation" below; as of 2026-12):

- **DNS-based endpoint** (recommended by Google). Each cluster gets a unique DNS name for
  its API server, reachable from anywhere that can reach Google Cloud APIs: CI runners,
  laptops, other clouds. Access is decided by **IAM** (and optionally VPC Service Controls,
  for context such as network origin), not by source IP. No bastion hosts, no VPN to the
  cluster's VPC, no authorized-networks list to maintain.
- **IP-based endpoints**: an external IP, an internal IP, or both. Restrict them with
  **authorized networks** (up to 100 CIDRs). The older "private cluster" terms map here:
  "private endpoint" means only the internal IP is enabled.

Separately, **private nodes** have only internal IPs, so nothing outside can reach them, and
they need **Cloud NAT** (or a proxy) for outbound internet access (pulling public images,
calling SaaS APIs) and **Private Google Access** on the subnet for Google APIs (on by default
in many setups, required in Shared VPC). The control plane talks to nodes over internal IPs
whether the nodes are private or not.

A typical production posture: DNS-based endpoint only, IP endpoints disabled, private nodes,
Cloud NAT with enough NAT IPs (and dynamic port allocation) for the cluster's outbound
connection rate.

```bash
# which endpoints a cluster exposes (field names version-sensitive, as of 2026-12)
gcloud container clusters describe shop-prod-use1 --location=us-east1 \
  --format='yaml(controlPlaneEndpointsConfig)'
```

### Container-native load balancing and NEGs

GKE's HTTP(S) load balancers send traffic **straight to pods** through **network endpoint
groups (NEGs)**: per-zone lists of `pod IP:port` that the NEG controller in the cluster keeps
in sync with each Service's ready endpoints. Consequences:

- The load balancer's **health checks probe pods**, on the pods' port (the Service's
  `targetPort`), from Google's health-check ranges.
- **Proxied traffic also comes from Google's ranges.** For Application Load Balancers the
  proxies (Google Front Ends for global LBs, Envoy proxies in a **proxy-only subnet** for
  regional and internal ones) open new connections to the pods. So the firewall and any
  NetworkPolicy must admit those sources too.
- **Readiness gates.** GKE adds a readiness gate so a new pod counts as ready only once the
  load balancer reports it healthy. A rollout therefore can't outrun the LB.

The firewall rule that every cluster with container-native LBs needs (Google documents
`35.191.0.0/16` and `130.211.0.0/22` for health checks of these load balancers; check the
health-check page for your LB type, as of 2026-12):

```bash
gcloud compute firewall-rules create allow-google-health-checks \
  --network=shop-vpc --direction=INGRESS --action=ALLOW \
  --source-ranges=35.191.0.0/16,130.211.0.0/22 \
  --target-tags=gke-shop-prod-use1-node \
  --rules=tcp:8080,tcp:9090
```

The ports are the **container** ports. A rule for `tcp:80` because "the Service is on 80"
is the classic mistake. GKE creates some health-check rules itself for the load balancers it
manages; in Shared VPC, or with hierarchical firewall policies that deny by default, it may
not be able to, and the network team must.

### The GKE Gateway controller

GKE implements the Gateway API with a controller that runs in Google's control plane (no pods
in your cluster). Each **GatewayClass** maps to a kind of load balancer (as of 2026-12, see
"Gateway API" below):

| GatewayClass | Load balancer | Scope |
|---|---|---|
| `gke-l7-global-external-managed` | global external Application Load Balancer | single cluster |
| `gke-l7-regional-external-managed` | regional external Application Load Balancer | single cluster |
| `gke-l7-rilb` | regional internal Application Load Balancer | single cluster |
| `gke-l7-gxlb` | classic global external Application Load Balancer | single cluster |
| `gke-l7-global-external-managed-mc`, `gke-l7-regional-external-managed-mc`, `gke-l7-rilb-mc`, `gke-l7-cross-regional-internal-managed-mc` | the same, spanning clusters | multi-cluster |

The regional and internal classes need a **proxy-only subnet** in the region (purpose
`REGIONAL_MANAGED_PROXY`), where the load balancer's Envoy proxies get their addresses. The
`-mc` classes need a fleet and multi-cluster Services (below); using one in a single-cluster
setup leaves the Gateway unprogrammed.

The usual ownership split, which Gateway API was designed for:

- The **platform team** owns `GatewayClass` choice and the **Gateway** in an infra namespace:
  addresses, listeners, TLS certificates, and which namespaces may attach routes
  (`allowedRoutes`).
- **App teams** own **HTTPRoutes** in their namespaces that reference the Gateway, plus their
  Services and per-backend policies.

```yaml
# platform: infra/external accepts routes from namespaces it has approved by label
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata: {name: external, namespace: infra}
spec:
  gatewayClassName: gke-l7-global-external-managed
  listeners:
    - name: https
      protocol: HTTPS
      port: 443
      hostname: "*.example.com"
      tls:
        mode: Terminate
        certificateRefs: [{name: wildcard-example-com}]
      allowedRoutes:
        namespaces:
          from: Selector
          selector: {matchLabels: {gateway-access: external}}
```

A route attaches only if **all** of these hold, and `kubectl describe httproute` shows which
failed in `status.parents[].conditions` (`Accepted: False` with a reason such as
`NotAllowedByListeners` or `NoMatchingListenerHostname`):

1. its `parentRefs` name an existing Gateway (and `namespace` when it's not the route's own)
   and, if given, an existing listener (`sectionName`);
2. the listener's `allowedRoutes` admits the route's namespace (the default, `Same`, admits
   only the Gateway's own namespace);
3. the route's `hostnames` intersect the listener's `hostname`.

Inside an attached route, matching follows the Gateway API rules: `Exact` beats `PathPrefix`,
the **longest** prefix wins, and prefixes match **whole path segments** (`/api` matches
`/api` and `/api/v1`, not `/apix`). Path types are `Exact`, `PathPrefix` and
`RegularExpression`; Ingress's `Prefix` is not one of them. A `backendRef` names a Service
and **the Service's port** (not the container port), in the route's namespace unless a
`ReferenceGrant` allows another.

### Health checks: HealthCheckPolicy and GCPBackendPolicy

GKE's **Ingress** controller can infer a health check from a pod's readiness probe. The
**Gateway** controller doesn't: without a policy, it creates a default check whose request
path is `/`. Many apps answer `/` with a redirect to a login page (302) or a 404, which
counts as unhealthy: Google's health checks need a **200**. Configure it with a
**HealthCheckPolicy** (`networking.gke.io/v1`) attached to the Service:

```yaml
apiVersion: networking.gke.io/v1
kind: HealthCheckPolicy
metadata:
  name: storefront
  namespace: store            # must be the Service's namespace
spec:
  default:
    checkIntervalSec: 10
    timeoutSec: 5             # must not exceed checkIntervalSec
    healthyThreshold: 2
    unhealthyThreshold: 3
    config:
      type: HTTP
      httpHealthCheck:
        portSpecification: USE_SERVING_PORT   # probe the endpoint's (pod's) port
        requestPath: /healthz
  targetRef:
    group: ""
    kind: Service
    name: storefront
```

Rules worth remembering (GKE docs, as of 2026-12): the policy must be in the **same namespace
as the Service**; one policy per Service; the Service must be referenced by a route for the
controller to process the policy; probes can't send custom headers such as `Authorization`,
so the health path must not need auth. For multi-cluster Gateways the target is a
`ServiceImport` (`group: net.gke.io`) instead.

**GCPBackendPolicy** (same API group) sets the other backend-service settings: timeout,
**connection draining**, Cloud Armor security policy, session affinity, logging. Draining
matters for zero-downtime rollouts: it gives in-flight requests time to finish when an
endpoint leaves the NEG.

For **Ingress**, the older equivalents are the **BackendConfig** CRD (`cloud.google.com/v1`),
attached with the Service annotation `cloud.google.com/backend-config`, and the
`cloud.google.com/neg: '{"ingress": true}'` annotation (the default on VPC-native clusters).
You'll meet both in older estates.

### Internal load balancers

- **L4, a Service.** `type: LoadBalancer` with the annotation
  `networking.gke.io/load-balancer-type: "Internal"` creates an internal passthrough Network
  Load Balancer with an IP from the subnet. Clients see the backend's real port; no proxy.
- **L7, a Gateway.** `gke-l7-rilb` creates a regional internal Application Load Balancer
  (proxy-only subnet required). `gke-l7-cross-regional-internal-managed-mc` spans regions.

Internal clients in other regions of the same VPC can reach a regional internal LB only if
**global access** is enabled on it.

### Multi-cluster: MCS and multi-cluster Gateway (overview)

When the same service runs in clusters in several regions (l04), GKE can put one load
balancer in front of all of them:

1. Register the clusters to a **fleet** (a grouping of clusters, usually per environment).
2. Enable **multi-cluster Services (MCS)**: a `ServiceExport` in each cluster publishes a
   Service; GKE creates a matching `ServiceImport` in every cluster of the fleet, backed by
   the pods of every exporting cluster.
3. Choose a **config cluster** where the multi-cluster Gateway and routes live, and use an
   `-mc` GatewayClass. Routes reference `ServiceImport`s instead of Services.

The global load balancer then sends each user to the closest healthy cluster and fails over
when a region's backends go unhealthy. l04 covers how to use that in a failover design.

### EKS: the same pieces

- **Control-plane access:** public endpoint with source CIDR restrictions, private endpoint,
  or both. API access is controlled by IAM through **access entries** (the newer API) or the
  `aws-auth` ConfigMap (legacy). There is no DNS-plus-IAM-only endpoint mode like GKE's; a
  private-only endpoint means CI must run inside (or be routed into) the VPC.
- **Egress:** a NAT gateway per AZ in public subnets (and a bill per gateway-hour and per GB);
  VPC endpoints for AWS APIs (ECR, S3, STS) to keep that traffic off the NAT.
- **Load balancers:** the **AWS Load Balancer Controller** (installed by you, or built into
  EKS Auto Mode) creates an **ALB** for an Ingress with `ingressClassName: alb` and an **NLB**
  for a `type: LoadBalancer` Service. Target type: `alb.ingress.kubernetes.io/target-type: ip`
  (pods directly, the NEG equivalent, required for Fargate) or `instance` (NodePort on nodes).
  Recent controller versions also implement the Gateway API (version-sensitive, as of 2026-12:
  check the controller's docs before relying on it).
- **Health checks:** annotations on the Ingress or Service
  (`alb.ingress.kubernetes.io/healthcheck-path`, `...-port`, `...-success-codes`), not a
  separate policy object. The ALB marks a target healthy on 200 by default; the success codes
  are configurable, unlike GKE's.
- **Health-check reachability:** security groups, not VPC firewall rules. With `ip` targets,
  the pods' security group (the node's, or the pod's own with security groups for pods) must
  allow the load balancer's security group on the container port. The controller can manage
  those rules for you.
- **Internal:** `alb.ingress.kubernetes.io/scheme: internal`, or for NLBs
  `service.beta.kubernetes.io/aws-load-balancer-scheme: internal`.
- **Multi-cluster:** no direct equivalent of multi-cluster Gateway. Typical designs use
  Route 53 (latency or failover records) or Global Accelerator in front of one ALB per region,
  or Amazon VPC Lattice.

## Try it

**1. Read a route's status the way the controller writes it.** Gateway API CRDs are on the
practice cluster, but no controller programs these Gateways, so status stays empty. That's
still useful: the API server validates your objects.

```bash
kubectl create namespace l03-try
cat <<'EOF' | kubectl -n l03-try apply --dry-run=server -f -
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata: {name: demo}
spec:
  parentRefs: [{name: external, namespace: infra}]
  rules:
    - matches: [{path: {type: Prefix, value: /api}}]
      backendRefs: [{name: api, port: 80}]
EOF
# expect an error naming the allowed values of path.type
kubectl delete namespace l03-try
```

Fix the path type and run it again; the dry run succeeds. On a real GKE cluster you'd then run
`kubectl describe httproute demo` and read `status.parents[].conditions`.

**2. Work out NEG health-check reachability by hand.** For a Service with `port: 80,
targetPort: 8080`, a default-deny NetworkPolicy in its namespace, and a firewall rule allowing
`tcp:80` from Google's ranges: list each hop of a health-check probe (source range,
destination IP and port) and say which rule drops it.

**3. (Optional, with a GKE cluster.)** Look at a real backend's health:

```bash
gcloud compute backend-services list --filter='name~gkegw'
gcloud compute backend-services get-health BACKEND_SERVICE --global
kubectl get svcneg -A          # the NEG controller's view (ServiceNetworkEndpointGroup)
```

## Common mistakes

- **Firewall or NetworkPolicy opened for the Service port instead of the container port.**
  With NEGs the probes and the proxied traffic hit the pod's port. Every backend
  `UNHEALTHY`, `502`, pods fine through `kubectl port-forward`.
- **Health check on `/`** for an app that redirects `/` to a login page: 302 is unhealthy.
- **HealthCheckPolicy in the Gateway's namespace** instead of the Service's: it silently
  doesn't apply, and the default `/` check is used.
- **Route not attached** because the listener's `allowedRoutes` defaults to `Same`, or a
  `parentRefs` name or `sectionName` typo. Symptom: 404 from the load balancer for every
  path; `Accepted: False` in the route status.
- **Ingress habits in HTTPRoutes:** `type: Prefix`, or a `backendRef` port that is the
  container port.
- **An `-mc` GatewayClass without a fleet**, or a regional class without a proxy-only subnet:
  the Gateway never gets an address, or gets one and never serves.
- **NAT port exhaustion** on private clusters with many outbound connections to one
  destination (l07): intermittent timeouts under load.
- **IP authorized networks as the only control-plane protection,** with CI runners on
  changing IPs that someone keeps adding to the list.

## AWS ↔ GCP

| | GKE | EKS |
|---|---|---|
| API access control | DNS-based endpoint + IAM (+ VPC SC), or IP endpoints + authorized networks | public endpoint CIDRs / private endpoint; IAM access entries |
| Private egress | Cloud NAT | NAT gateway per AZ; VPC endpoints |
| L7 to pods | Gateway / Ingress with NEGs | ALB with `target-type: ip` |
| L4 to pods | `type: LoadBalancer` (passthrough NLB) | NLB via the AWS LB Controller, `ip` or `instance` targets |
| L7 controller | built into GKE (runs in Google's control plane) | AWS Load Balancer Controller (in-cluster, or built into Auto Mode) |
| Health-check config | HealthCheckPolicy (Gateway), BackendConfig (Ingress) | annotations on Ingress/Service |
| Health-check reachability | VPC firewall from Google's ranges, NetworkPolicy | security groups (node, pod or LB-managed) |
| Backend settings | GCPBackendPolicy | annotations; target group attributes |
| Internal L7 | `gke-l7-rilb` (+ proxy-only subnet) | ALB `scheme: internal` |
| Multi-cluster L7 | fleet + MCS + `-mc` GatewayClass | Route 53 / Global Accelerator / VPC Lattice |

## Check yourself

1. A Service has `port: 80, targetPort: 8080` behind a GKE Gateway. Which port does the load
   balancer's health check hit, and which port must the firewall allow?
2. An HTTPRoute in namespace `store` references Gateway `infra/external`, and every request
   gets a 404 from the load balancer. Name three things in the route's or Gateway's spec that
   could cause it, and where you'd see which one it is.
3. Why does a HealthCheckPolicy that works for Ingress-era apps still matter after you move
   to Gateway, and what's the default without one?
4. What does the DNS-based control-plane endpoint change about how CI reaches the cluster?
5. On EKS, what is the equivalent of a NEG, and when is it mandatory?
6. What does a multi-cluster Gateway route to instead of a Service, and what creates it?

<details>
<summary>Answers</summary>

1. The pods' port, 8080 (container-native LB probes endpoints directly). The firewall must
   allow Google's health-check ranges to 8080 on the nodes' (pods') addresses; port 80 is
   only the ClusterIP port inside the cluster.
2. `parentRefs` name or namespace wrong; `sectionName` naming a listener that doesn't exist;
   the listener's `allowedRoutes` not admitting `store` (default `Same`); hostnames that don't
   intersect the listener's. `kubectl describe httproute` shows `status.parents[].conditions`
   with the reason.
3. The Gateway controller doesn't infer health checks from readiness probes; without a policy
   it probes `/`, which many apps don't answer with 200.
4. CI authenticates with IAM to a Google-managed DNS name from anywhere with access to Google
   APIs; no runner IPs in an allowlist, no bastion or VPN into the VPC. Access is revoked by
   removing IAM, not by editing CIDR lists.
5. An ALB (or NLB) target group with target type `ip`, which targets pod IPs directly. It's
   mandatory for pods on Fargate, which have no node to target.
6. A `ServiceImport`, created by multi-cluster Services in every fleet cluster when clusters
   export the Service with a `ServiceExport`.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a storefront moved to the shared GKE Gateway and
every request fails. Fix the manifests (Gateway, HTTPRoute, HealthCheckPolicies,
NetworkPolicies) and the firewall rule; `verify.sh` models attachment, routing, health checks
and reachability offline, and dry-runs the objects against the k3d API server.

## Further reading

- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 7 (networking in EKS),
  ch 10 (private clusters and advanced networking), ch 18 (load balancing with the AWS Load
  Balancer Controller).
- *AWS for Solutions Architects*, 2nd ed.: ch 4 (VPCs, NAT, PrivateLink, Route 53, load
  balancing at the edge).
- GKE network isolation and control-plane endpoints (version-sensitive, as of 2026-12):
  <https://cloud.google.com/kubernetes-engine/docs/concepts/network-isolation>
- Container-native load balancing:
  <https://cloud.google.com/kubernetes-engine/docs/concepts/container-native-load-balancing>
- Gateway API on GKE (GatewayClasses):
  <https://cloud.google.com/kubernetes-engine/docs/concepts/gateway-api>
- Configure Gateway resources with policies (HealthCheckPolicy, GCPBackendPolicy):
  <https://cloud.google.com/kubernetes-engine/docs/how-to/configure-gateway-resources>
- Health check concepts and probe source ranges:
  <https://cloud.google.com/load-balancing/docs/health-check-concepts>
- Proxy-only subnets: <https://cloud.google.com/load-balancing/docs/proxy-only-subnets>
- Internal passthrough load balancers on GKE:
  <https://cloud.google.com/kubernetes-engine/docs/concepts/service-load-balancer>
- Ingress health checks and BackendConfig:
  <https://cloud.google.com/kubernetes-engine/docs/how-to/ingress-configuration>
- Multi-cluster Services: <https://cloud.google.com/kubernetes-engine/docs/concepts/multi-cluster-services>
- Multi-cluster Gateways:
  <https://cloud.google.com/kubernetes-engine/docs/how-to/deploying-multi-cluster-gateways>
- Cloud NAT: <https://cloud.google.com/nat/docs/overview>
- Gateway API HTTPRoute matching: <https://gateway-api.sigs.k8s.io/api-types/httproute/>
- AWS Load Balancer Controller: <https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/>
- EKS cluster endpoint access: <https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html>
- EKS access entries: <https://docs.aws.amazon.com/eks/latest/userguide/access-entries.html>
