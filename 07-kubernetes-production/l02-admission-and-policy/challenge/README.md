# l02 challenge: platform guardrails with ValidatingAdmissionPolicy

**Type:** build to a contract. **Time:** 60-90 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`, Kubernetes 1.30+), `jq`. Namespaces `m07-l02-apps`,
`m07-l02-system` and `m07-l02-sandbox`, plus cluster-scoped policies named `m07-l02-*`.

## The ticket

> **PLAT-388** · Priority: high
>
> The compliance team wants five workload rules enforced at admission in every tenant
> namespace before the next assessment, and one rule rolled out as a warning first. We
> don't want another webhook on the request path, so use the built-in
> ValidatingAdmissionPolicy. A colleague started on the hostPath rule before going on
> leave; it's in `work/policies.yaml`. Nobody has seen it block anything.

## Setup

```bash
./setup.sh
```

| Namespace | Labels | What it is |
|---|---|---|
| `m07-l02-apps` | `policy.example.com/enforce=true` | a tenant namespace: the rules apply |
| `m07-l02-system` | `policy.example.com/enforce=true`, `policy.example.com/exempt=true` | a platform system namespace (log agents need hostPath): **exempt** from every rule |
| `m07-l02-sandbox` | neither | not managed by these policies: nothing applies |

The ConfigMap `m07-l02-system/allowed-registries` is the platform's parameter: key
`prefixes` holds a comma-separated list of image prefixes tenants may pull from. Write your
policies in `work/` and `kubectl apply -f work/`.

Setup also installs `m07-l02-canary`, a tiny platform self-test policy that only matches
specially labelled ConfigMaps in the sandbox. `verify.sh` uses it to check that the API
server resolves policy parameters before grading yours; leave it alone. If verify stops
with NOT RUNNABLE about parameters, the cluster's API server has stopped picking up
parameter objects (it has been seen on k3s after parameterised policies were deleted):
restart it with `k3d cluster stop practice && k3d cluster start practice`, then
`./teardown.sh && ./setup.sh`.

## The contract

In every namespace labelled `policy.example.com/enforce=true` and **not** labelled
`policy.example.com/exempt=true`, on **CREATE and UPDATE** of **Pods and Deployments**:

| # | Rule | Action | The message must mention |
|---|---|---|---|
| 1 | Every image (containers **and** init containers) has an explicit tag that isn't `latest`, or is pinned by digest (`@sha256:...`). No tag counts as `latest`. | Deny | `latest` |
| 2 | Every image starts with one of the prefixes in `allowed-registries`. The list is read from the ConfigMap at admission time: adding a prefix there must take effect without touching any policy. | Deny | `registry` |
| 3 | The object has the labels `app.kubernetes.io/name` and `team`. A Deployment's pod template has them too. | Deny | `label` |
| 4 | No `hostPath` volumes. | Deny | `hostPath` |
| 5 | Every container, init containers included, sets `limits.cpu` and `limits.memory`. | Deny | `limit` |
| 6 | Every container in `containers` has a `readinessProbe`. | **Warn and Audit**, never Deny | `readiness` |

A compliant object draws no warning at all. Everything in `m07-l02-system` and
`m07-l02-sandbox` is admitted with no warning, whatever it breaks.

## Done when

`./verify.sh` prints PASS. It sends about 40 good and bad Pods and Deployments with
`kubectl apply --dry-run=server` (admission runs on dry runs), updates a real Deployment,
and edits `allowed-registries` for a few seconds to check rule 2 reads it. It never reads
your CEL.

## Rules

- No AI assistance. The ValidatingAdmissionPolicy docs and `kubectl explain
  validatingadmissionpolicy.spec` are what you need. Read `.status.typeChecking` on your
  policies.
- Built-in admission only: no webhooks, Gatekeeper or Kyverno.
- Every policy and binding is named `m07-l02-...` and labelled
  `course: platform-engineering`.
- **Scope every binding to the namespaces above.** A binding with no `namespaceSelector`
  applies to the whole cluster, `kube-system` included. If you lock yourself out of
  something, `./teardown.sh` removes every `m07-l02-*` policy first.

## Clean up

```bash
./teardown.sh
```

It deletes every `m07-l02-*` policy and binding, then the namespaces. It leaves `work/`
alone.
