# l02 challenge: the WebService platform API

**Type:** build to a contract. **Time:** 2-3 hours. **Needs:** k3d cluster `practice`
(context `k3d-practice`), `kubectl`, `python3`, `jq` (for trying things by hand), and Go
1.25+ only if you write the renderer in Go. Namespaced objects live in `m15-l02-*`
namespaces; the one cluster-scoped object is the CRD, group `l02.course.example.dev`,
labelled `course=platform-engineering`.

## The ticket

> **PLAT-812** · Priority: high
>
> 400 services, eleven Deployment styles. Half have no PDB, a third run as root, and
> nobody can tell which NetworkPolicy belongs to what. We want one developer-facing API,
> `WebService`, that asks teams for what only they know (image, port, how important, how
> big, who may call it) and derives everything else from platform policy.
>
> Step one is the API and a renderer that turns a WebService into Kubernetes objects. It
> runs in the GitOps pipeline for now; it may become a controller later, so write it as a
> pure function: one WebService in, objects out. Keep the API small. Every field we add we
> support for years.

## Setup

```bash
./setup.sh        # namespaces + copies starter/ (crd.yaml, render) to work/
kubectl apply --server-side -f work/crd.yaml      # after every CRD edit
kubectl apply -f samples/
```

| Namespace | Labels |
|---|---|
| `m15-l02-payments` | `platform.example.dev/team=payments` |
| `m15-l02-search` | `platform.example.dev/team=search` |
| `m15-l02-gateway` | `platform.example.dev/role=gateway` (the ingress gateway runs here) |
| `m15-l02-orphan` | no team label |

## Contract: the API (`work/crd.yaml`)

CRD `webservices.l02.course.example.dev`, labelled `course=platform-engineering`, kind
`WebService`, **namespaced**, short name `ws`, version `v1alpha1` (served, storage).

| Field | Rules |
|---|---|
| `spec.image` | required. Pinned: either a digest (`...@sha256:<64 hex>`) or a tag that is not `latest`. A registry host may include a port |
| `spec.port` | integer, 1024-65535, default `8080` |
| `spec.tier` | `critical`, `standard` or `batch`, default `standard` |
| `spec.size` | `s`, `m` or `l`, default `s` |
| `spec.exposure` | `internal` or `public`, default `internal` |

- Unknown fields are refused (`kubectl apply --validate=strict` fails on them): no
  `x-kubernetes-preserve-unknown-fields` anywhere under `spec`.
- **Field budget: at most 8 leaf fields under `spec`.** A leaf is any property that is not
  an object with its own `properties`, counted through nested objects and array items. The
  five above use 5; you may add up to three of your own design (a health-check path, say),
  optional and defaulted or validated.

## Contract: the renderer

`work/render`, any executable (the starter is Python), or a Go `main` package in `work/`
with a `go.mod` (`verify.sh` builds it). Input on stdin, one JSON object:

```json
{"webService": <the WebService exactly as the API server returns it>,
 "namespace":  <its Namespace as the API server returns it>}
```

Output on stdout: a JSON `{"apiVersion": "v1", "kind": "List", "items": [...]}`. Exit 0.
The same input always gives byte-identical output.

**Every** generated object is named after the WebService, sets `metadata.namespace`, has
the labels `app.kubernetes.io/name=<name>`, `app.kubernetes.io/managed-by=webservice-renderer`
and `platform.example.dev/team=<the namespace's team label>`, and a controller
`ownerReference` to the WebService (`apiVersion`, `kind`, `name`, `uid`,
`controller: true`). If the namespace has **no team label**, the renderer refuses: exit
non-zero, a reason on stderr.

| Object | Platform policy |
|---|---|
| Deployment | **no `spec.replicas`** (the HPA owns it); selector includes `app.kubernetes.io/name=<name>`; pod labels `app.kubernetes.io/name` and `platform.example.dev/team`; one container named `app`, image exactly `spec.image`, `containerPort` = `spec.port`; a readiness and a liveness probe (`httpGet` or `tcpSocket`) on that port; pod or container `runAsNonRoot: true` and `seccompProfile.type: RuntimeDefault`; container `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, `capabilities.drop: [ALL]`; `automountServiceAccountToken: false`; resources from the size table; tier `critical` adds a `topologySpreadConstraints` entry on `kubernetes.io/hostname` with `maxSkew: 1` selecting its pods |
| Service | `ClusterIP`, one port: `80` → targetPort `spec.port`; selector matches the pods |
| HorizontalPodAutoscaler | `autoscaling/v2`, targets the Deployment, CPU `averageUtilization: 70`, min/max from the tier table |
| PodDisruptionBudget | `maxUnavailable: 1`, selecting the pods; **not** generated for tier `batch` |
| NetworkPolicy | selects the pods, restricts Ingress. Allows pods in the **same namespace**; if `exposure: public`, also pods in the **gateway namespace** (label `platform.example.dev/role=gateway`); blocks every other namespace |

| Size | CPU request | Memory request and limit | CPU limit |
|---|---|---|---|
| `s` | `100m` | `128Mi` | none |
| `m` | `250m` | `512Mi` | none |
| `l` | `1` | `2Gi` | none |

| Tier | HPA min-max | PDB |
|---|---|---|
| `critical` | 3-10 | yes |
| `standard` | 2-5 | yes |
| `batch` | 1-3 | no |

## Done when

`./verify.sh` prints PASS (about 30-60 seconds). It installs your CRD and checks its
names and field budget; sends about 15 good and bad WebServices as server-side dry runs
(bad ones must be refused, defaults must be stored); creates the `samples/`; renders each
twice (identical output required) and checks every object against the tables above,
evaluating the NetworkPolicy for four callers; applies the objects for real with
server-side apply; checks that `m15-l02-orphan/stray` is refused; and deletes one
WebService to see its objects garbage-collected. It lists everything that failed.

## Rules

- No AI assistance. `kubectl explain`, the Kubernetes docs and the tutorial are your
  references.
- Write the renderer so its core is a pure function you could unit-test, then test it.
- In `MY-NOTES.md`, write down every field you considered adding to the API and why it
  did or didn't make the budget.
- Don't edit `verify.sh` or `samples/`.

## Clean up

```bash
./teardown.sh   # deletes the m15-l02-* namespaces and the CRD; leaves work/ alone
```
