# Kubernetes: write the manifests for a new API, from the spec

**Budget:** ~25m  ·  **Needs:** k3d `practice` cluster, kubectl, Python 3
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## The ask

From the service-onboarding ticket:

> `api` is moving onto the platform. The team sent a spec, not YAML. Write the Deployment,
> Service and PodDisruptionBudget, get it serving, and make sure a slow start doesn't get it
> killed and a node drain doesn't take it down.

Nothing is broken here: this is a **writing** drill. "Write a Deployment with probes and
resources from this spec" is a standard live-coding prompt, with the docs allowed but no
generator. Write it from memory first, then check `kubectl explain` (not the web) for what
you don't remember.

## The spec

Everything in namespace `drill-b13`. Write it in `manifests/api.yaml` (one file, documents
separated by `---`).

**Deployment `api`**

- 3 replicas. Pods labelled `app.kubernetes.io/name: api`, and that's the selector.
- Rolling updates that never drop below 3 ready pods: `maxUnavailable: 0`, `maxSurge: 1`.
- One container, named `api`, image `nginxinc/nginx-unprivileged:1.27-alpine`. It listens on
  8080; declare that port and name it `http`.
- Three probes, each an HTTP GET of `/` on the `http` port:

  | Probe | periodSeconds | failureThreshold | other |
  | --- | --- | --- | --- |
  | startup | 2 | 30 | (up to 60 s to start before the others take over) |
  | readiness | 5 | 2 | |
  | liveness | 10 | 3 | timeoutSeconds 2 |

- Resources: requests `cpu: 50m`, `memory: 64Mi`; limit `memory: 128Mi`; **no CPU limit**.
- Runs as non-root (`runAsNonRoot: true`, pod or container level) with
  `allowPrivilegeEscalation: false` on the container.

**Service `api`**: ClusterIP, port 80, forwarding to the pods' `http` port.

**PodDisruptionBudget**: covers the api pods and, with all three healthy, allows exactly one
voluntary disruption at a time. (`minAvailable` or `maxUnavailable`: your call; be ready to
say which and why.)

## Setup

```bash
./setup.sh      # recreates an empty drill-b13 namespace
# write manifests/api.yaml, then:
kubectl -n drill-b13 apply -f manifests/api.yaml
```

Runs on the k3d `practice` cluster.

## Grading

```bash
./verify.sh
```

Checks the live objects, however you applied them: 3/3 Ready; the strategy, probes,
resources and security settings above; three ready endpoints behind the Service and a 200
from `http://api/` inside the namespace; and a PDB covering exactly the 3 api pods with one
disruption allowed.

Keep notes in `MY-NOTES.md`. Be ready to say out loud, without notes: what each probe does
when it fails and which one restarts the container; why the startup probe exists instead of a
big `initialDelaySeconds`; why liveness is slower and more tolerant than readiness; what
`maxUnavailable: 0` costs you during a rollout; and what the PDB does (and doesn't) protect
against.

## Rules

- **No AI assistance.**
- Restate the spec before you type. Get the Deployment Ready first, then the Service, then
  the PDB.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
