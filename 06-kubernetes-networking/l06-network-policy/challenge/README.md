# m06-l06 challenge: least privilege for the three-tier app

**Type:** build to a contract. **Time:** 40-60 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`) with NetworkPolicy enforcement (k3s enforces it by
default). Namespaces `m06-l06` (yours) and `m06-l06-mon` (the monitoring team's).

## The ticket

> **SEC-214** · Priority: medium
>
> The audit found that every pod in the shop namespace can reach every other pod, and the
> database is reachable from the web tier. Please put the shop on a least-privilege network
> baseline before the re-audit. The flows below are the complete list of what the app needs.
> Anything not on the list must be blocked.

## What's running

| Namespace | Deployment / Service | Labels | Listens on |
|---|---|---|---|
| `m06-l06` | `web` | `app=web, tier=web` | 8080 (app), 9090 (metrics) |
| `m06-l06` | `api` | `app=api, tier=api` | 8080 (app), 9090 (metrics) |
| `m06-l06` | `db` | `app=db, tier=db` | 5432 (database), 9090 (metrics) |
| `m06-l06-mon` | `prometheus` | `app=prometheus` | nothing (it only scrapes) |
| `m06-l06-mon` | `canary` | `app=canary` | 7000 |

Each Service has the same name as its Deployment and exposes the same ports.

## The contract

In namespace `m06-l06`, every pod is denied all ingress and all egress by default. Then
exactly these flows are allowed:

| From | To | Port |
|---|---|---|
| `web` | `api` | TCP 8080 |
| `api` | `db` | TCP 5432 |
| `prometheus` pods in `m06-l06-mon` | `web`, `api`, `db` | TCP 9090 |
| every pod in `m06-l06` | the cluster DNS (CoreDNS in `kube-system`) | UDP and TCP 53 |

Everything else must fail, including: any other tier-to-tier flow, other ports on the same
pods (`web` to `api:9090`, `api` to `db:9090`), any pod in `m06-l06-mon` that isn't
`prometheus` (the `canary`), `prometheus` to anything but 9090, and any egress from the shop
to other namespaces.

## Setup

```bash
./setup.sh
```

Write your policies in `work/` (for example `work/policies.yaml`) and `kubectl apply` them.
The grader checks the live cluster, so what's applied is what counts.

## Done when

`./verify.sh` prints PASS. From inside each pod it tries every flow in the contract plus a
set of flows that must be denied, and resolves Service names. It lists every flow that's
wrong.

## Rules

- All your policies go in `m06-l06`. Don't create policies in `m06-l06-mon` (it belongs to
  another team; the grader fails if it finds any there), and don't change any Deployment,
  Service or label.
- Before you write YAML, write the matrix in `MY-NOTES.md`: for each flow, which policy
  allows it in each direction.
- Prove each policy with your own probe before you run the grader. Every pod has
  `python3 /kit/kit.py probe <host:port> ...` and `probe dns:<name>`.

## Clean up

```bash
./teardown.sh      # deletes both namespaces; your work/ is kept
```
