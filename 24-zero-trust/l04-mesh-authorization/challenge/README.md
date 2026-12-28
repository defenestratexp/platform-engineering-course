# l04 challenge: money moves with a header

**Type:** break/fix to a contract. **Time:** 45-60 minutes. **Needs:** Docker, k3d,
kubectl, about 2.5 GB of free memory. Runs on the throwaway cluster `course-zt` (context
`k3d-course-zt`) with Istio 1.32.2, which `setup.sh` creates and installs. Namespaces
`m24-l04` (sidecar injection on) and `m24-l04-legacy` (no sidecars).

## The ticket

> **SEC-2404** · Priority: critical
>
> The ledger joined the mesh last month, with an authorization policy and an admission
> guardrail (`work/security.yaml`). The pentest report:
>
> 1. From a pod in `m24-l04-legacy`, outside the mesh, they sent
>    `POST /transfer` to the ledger with the header `x-caller: orders`. It went through.
> 2. The `web` tier, which has no business with money, reads every balance.
> 3. They deployed a copy of the ledger with `sidecar.istio.io/inject: "false"` into
>    `m24-l04`. Nothing stopped it, and it had no policy in front of it.
>
> Meanwhile the orders team says their transfers only work if they remember to send
> `x-caller`, which they shouldn't need to: the mesh knows who they are.

## Setup

```bash
./setup.sh
alias kzt='kubectl --context k3d-course-zt'
kzt -n m24-l04 get pods,svc,authorizationpolicy,peerauthentication
# make a call as orders (the clients run busybox wget):
kzt -n m24-l04 exec deploy/orders -c client -- wget -qO- -T 5 http://ledger.m24-l04.svc.cluster.local/balance
kzt -n m24-l04 exec deploy/orders -c client -- wget -qO- -T 5 --post-data=amount=5 http://ledger.m24-l04.svc.cluster.local/transfer
```

The ledger answers `GET /balance`, `POST /transfer` and `GET /healthz`, and does no
authorization itself. Callers in `m24-l04` each run as their own ServiceAccount: `orders`,
`reports`, `web`. `legacy` in `m24-l04-legacy` has no sidecar.

Your file is `work/security.yaml`; apply with `kzt apply -f work/security.yaml` (and
delete objects you remove from it). You may add Istio security resources and admission
policies. Don't change the workloads in `manifests/`.

## The contract

| Caller | `GET /balance` | `POST /transfer` |
|---|---|---|
| orders | 200 | 200 |
| reports | 200 | 403 |
| web | 403 | 403, even with `x-caller: orders` |
| legacy (outside the mesh) | no HTTP response at all | no HTTP response at all, with or without `x-caller` |

And in `m24-l04`, the API server rejects any pod that would run outside the mesh: one
labelled or annotated `sidecar.istio.io/inject: "false"`, or one with `hostNetwork: true`.
Ordinary pods are still admitted.

## Done when

`./verify.sh` prints PASS. It calls the ledger from each client (retrying briefly, since
policy takes a few seconds to reach the proxies) and asks the API server, with
server-side dry runs, whether the out-of-mesh pods would be admitted. It never reads your
YAML.

## Rules

- No AI assistance. `kubectl explain`, the Istio security reference pages and 07/l02 are
  your references.
- Identity comes from the mesh: no rule may depend on a header, a source IP, or a label of
  the caller.
- In `MY-NOTES.md`, explain each pentest finding before you fix it.

## Clean up

```bash
./teardown.sh        # deletes both namespaces and the m24-l04* admission objects, then the
                     # cluster if no other lesson uses it (--keep-cluster to keep it)
```
