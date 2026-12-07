# l03 challenge: the storefront behind the Gateway

**Type:** break/fix, offline, with an optional check against the k3d API server. **Time:**
60-90 minutes. **Needs:** Python 3 with the `yaml` module. Optional: the k3d cluster
`practice` with the Gateway API CRDs installed (standard channel); without them part B is
skipped and part A still grades. No cloud account.

## The ticket

> **STORE-882** · Storefront migration to the new Gateway: nothing works
>
> We moved `www.shop.example.com` from the old Ingress to the platform's shared Gateway
> (`infra/external`) this morning, in the staging copy of prod. The Gateway got an address.
> `/` gives 404, the API gives 404, and when we briefly pointed a test route at it everything
> came back 502 with all backends UNHEALTHY. The pods are fine: `kubectl port-forward` to
> either Service works. Manifests and the firewall rule are attached.

## What you have

```
work/                  yours to edit (copied from starter/ by setup.sh)
  namespaces.yaml      infra (platform) and store (app team)
  gateway.yaml         the shared Gateway
  routes.yaml          the store's HTTPRoute
  services.yaml        Deployments and Services for storefront and api
  policies.yaml        HealthCheckPolicies (GKE CRD, networking.gke.io/v1)
  networkpolicy.yaml   the store namespace's NetworkPolicies
  firewall.json        the VPC firewall rule for Google's health checks, as gcloud shows it
requirements.json      which requests must reach which backend, and which must not be served
app-contract.json      how each app answers HTTP on its container port; cluster facts
```

## Done when

`./verify.sh` prints PASS. It models what GKE would build from `work/`:

- **Part A (offline):** which load balancer the GatewayClass creates; whether the route
  attaches to the listener (parent reference, listener's allowed namespaces, hostnames);
  where each request in `requirements.json` goes, using Gateway API matching rules; whether
  each backend reference resolves to a Service port; whether each backend's health check
  would pass (policy attachment, path and port against `app-contract.json`, timing); and
  whether the VPC firewall and the NetworkPolicies let Google's probers and proxies reach the
  pods, which with container-native load balancing means the **pods' port**.
- **Part B (k3d, when the CRDs exist):** a server-side dry run of every Kubernetes object
  except Namespaces and GKE's own policy CRDs, so the API server's schema and validation rules
  check your YAML too. Nothing is created.

Every problem is reported as the symptom a user or the console would show, not as the fix.

## Rules

- Keep the names: Gateway `infra/external` with listener `http`, HTTPRoute
  `store/storefront`, Services `storefront` and `api`. Don't change the apps (images, ports,
  probes): they are what they are.
- The platform owns the Gateway, the store team owns everything in `store`. Prefer fixes that
  keep that split: the Gateway should accept routes from app namespaces the platform
  approves, not from everywhere. (`verify.sh` accepts any listener setting that admits the
  store's route; your notes should justify yours.)
- In `firewall.json`, edit the rule as it should exist; leave unrelated fields alone.
- Don't edit `requirements.json`, `app-contract.json`, `starter/` or `verify.sh`.
- Fill in `MY-NOTES.md`: each problem, the evidence, the fix, and the `gcloud`/`kubectl`
  command you'd use on a real cluster to see that symptom.

## Clean up

```bash
./teardown.sh     # removes work/ and namespace m09-l03
```
