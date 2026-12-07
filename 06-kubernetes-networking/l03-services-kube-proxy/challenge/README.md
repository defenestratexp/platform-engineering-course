# l03 challenge: echo answers nobody, and the audit log lies

**Type:** break/fix. **Time:** 30-50 minutes. **Needs:** k3d cluster `practice` with two
nodes (`kubectl` context `k3d-practice`), Docker, `jq`. Everything lives in namespace
`m06-l03`.

## Setup

```bash
./setup.sh
```

In `m06-l03`: Deployment `echo` (2 replicas), Service `echo` (ClusterIP, ports 80 and 9100),
Service `echo-public` (NodePort), and a `client` pod to call from. The manifests are in
`manifests/echo.yaml`.

`echo` answers `GET /cgi-bin/whoami` on its HTTP port with the pod that served the request and
the client address it saw (`pod=echo-... client=10.42.0.7`), and serves a metrics page on its
metrics port.

## The ticket

> **SRE-2291** · Priority: high
>
> We moved `echo` from the cloud cluster to this one yesterday, same manifests.
>
> 1. In-cluster callers get nothing from `http://echo/`. The pods are `Running` and the
>    dashboard shows 0/2 ready.
> 2. The metrics team says scraping `http://echo:9100/` returns the wrong page.
> 3. Partners call `echo` from outside the cluster through the `echo-public` node port. The
>    audit trail from `whoami` records a cluster address for every partner request instead of
>    the partner's own address. Compliance needs the real source address. Partners keep
>    using the node port; they are told which nodes to use.

## Done when

`./verify.sh` prints PASS. It checks:

- `echo` has 2 ready replicas, and a replacement pod becomes ready on its own (verify deletes
  one);
- from `client`, `http://echo/cgi-bin/whoami` answers, from both replicas, and the app sees
  the client pod's address;
- from `client`, `http://echo:9100/` returns the metrics page;
- `echo-public` is still reachable on a node port, and for a caller outside the cluster (a
  container on the k3d Docker network, hitting each node that runs an `echo` pod) the app
  records that caller's own address.

## Rules

- No AI assistance. Use `kubectl describe`, `kubectl get endpointslices -o yaml`,
  `kubectl explain service.spec`, `kubectl explain pod.spec.readinessGates`, and the nodes'
  NAT rules (`docker exec <node> iptables-save -t nat`).
- Start from what the cluster tells you, then read the manifest. In `MY-NOTES.md`, write
  which object and field each fault lives in, and the evidence.
- Fixing the live objects or `manifests/echo.yaml` (and re-applying) are both fine.
- Don't patch pod status by hand: there is no load balancer controller in this cluster, and
  verify replaces a pod to check.

## Clean up

```bash
./teardown.sh
```
