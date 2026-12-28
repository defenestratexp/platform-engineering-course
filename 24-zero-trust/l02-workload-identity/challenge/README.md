# l02 challenge: identities nobody checked

**Type:** break/fix to a contract. **Time:** 30-45 minutes. **Needs:** Docker, k3d,
kubectl, Python 3, about 2.5 GB of free memory. Runs on the throwaway cluster `course-zt`
(context `k3d-course-zt`), which `setup.sh` creates; namespaces `m24-l02` and
`m24-l02-sandbox`.

## The ticket

> **PLAT-2402** · Priority: high
>
> Last sprint we registered three workloads with SPIRE (trust domain `zt.example`) so they
> can do mTLS with SPIFFE identities. Before anyone writes an authorization rule against
> those identities, the pentest checked what each pod actually receives:
>
> - `orders` gets the **payments** identity and not its own.
> - The `debug` pod, which nobody registered, also gets the **payments** identity.
> - `reports` gets payments too, and nothing of its own. Its entry was copied from the
>   old cluster's runbook.
> - The payments SVID is valid for a day. Our standard is an hour or less.
>
> There's also a sandbox copy of orders in `m24-l02-sandbox`, running as a ServiceAccount
> also named `orders`. It must never be mistaken for the real one.

## Setup

```bash
./setup.sh
alias srv='kubectl --context k3d-course-zt -n spire exec spire-server-0 -c spire-server -- /opt/spire/bin/spire-server'
srv entry show
# what one workload receives:
kubectl --context k3d-course-zt -n m24-l02 exec deploy/orders -- \
  /opt/spire/bin/spire-agent api fetch x509 -socketPath /run/spire/sockets/agent.sock
```

`setup.sh` installs SPIRE 1.17.0 on `course-zt` (if it isn't there), creates the node alias
`spiffe://zt.example/ns/spire/sa/spire-agent` for the cluster's agents, deploys the
workloads and registers last sprint's entries. Registration entries live in the SPIRE
server, not in Kubernetes: you change them with `spire-server entry create`, `update` and
`delete`.

## The contract

| Workload | Namespace / ServiceAccount | Must receive |
|---|---|---|
| `orders` | `m24-l02` / `orders` | exactly one SVID: `spiffe://zt.example/ns/m24-l02/sa/orders` |
| `payments` | `m24-l02` / `payments` | exactly one SVID: `spiffe://zt.example/ns/m24-l02/sa/payments` |
| `reports` | `m24-l02` / `reports` | exactly one SVID: `spiffe://zt.example/ns/m24-l02/sa/reports` |
| `debug` | `m24-l02` / `default` | nothing |
| sandbox `orders` | `m24-l02-sandbox` / `orders` | nothing |
| any new ServiceAccount in `m24-l02` | | nothing |

Every X.509-SVID issued is valid for one hour or less.

## Done when

`./verify.sh` prints PASS. It waits a few seconds for the agent to sync, asks the Workload
API from inside each pod which SVIDs it gets and for how long, and also starts a workload
with a brand-new ServiceAccount to check it gets nothing.

## Rules

- No AI assistance. `spire-server entry create -h` (and `update -h`, `delete -h`), the lesson, and
  the SPIRE docs on registering workloads are what you need.
- Don't change the workloads or the SPIRE install; fix the registrations.
- In `MY-NOTES.md`, explain each finding: why that pod got that identity (or none).

## Clean up

```bash
./teardown.sh        # removes the m24-l02 entries and namespaces, then the cluster if no
                     # other module 24 lesson is using it (--keep-cluster to keep it)
```
