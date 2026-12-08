# l03 challenge: the TenantNamespace API

**Type:** build to a contract. **Time:** 60-90 minutes. **Needs:** k3d cluster `practice`
(context `k3d-practice`), `kubectl` 1.27+, `jq`. Everything is cluster-scoped: one CRD in
group `l03.course.example.dev`, and objects named `m13-l03-*`.

## The ticket

> **PLAT-655** · Priority: high
>
> Tenants will soon request namespaces by creating a `TenantNamespace` instead of opening
> a ticket. The controller is being written next sprint; first we need the API, and it has
> to reject bad requests at `kubectl apply` time with messages a tenant can act on. Last
> quarter's prototype took anything, and we spent a week cleaning up namespaces for teams
> called `Payments_Team ` and quotas of `lots`.
>
> The draft CRD is in `work/crd.yaml`. It installs, but it validates nothing.

## Setup

```bash
./setup.sh                                   # copies starter/crd.yaml to work/crd.yaml
kubectl apply --server-side -f work/crd.yaml # install it; repeat after every edit
```

## Contract

**The CRD**: name `tenantnamespaces.l03.course.example.dev`, labelled
`course=platform-engineering`, kind `TenantNamespace`, **cluster-scoped**, short name
`tns`, one version `v1alpha1` (served, storage).

**`spec`** (required):

| Field | Rules |
|---|---|
| `team` | required; 2-30 characters; lowercase letters, digits and `-`, starting with a letter and not ending with `-`; **immutable** after creation, message `team is immutable` |
| `tier` | one of `bronze`, `silver`, `gold`; default `bronze`; may not go straight from `gold` to `bronze` on an update, message `a gold tenant cannot drop straight to bronze` (gold to silver, and creating a bronze tenant, are fine) |
| `quota.cpu` | a Kubernetes quantity (`500m`, `2`); default `"2"`; a non-quantity is refused with a message containing `quota.cpu` |
| `quota.memory` | a Kubernetes quantity (`512Mi`, `4Gi`); default `"4Gi"`; a non-quantity is refused with a message containing `quota.memory` |
| `quota` | optional as a whole; when omitted, or partly given, the defaults above still apply |
| `allowedRegistries` | optional list of strings; at most 5; no duplicates |

- A `bronze` tenant may have at most 4 CPUs (`quota.cpu` up to `4`, so `3500m` is fine and
  `4500m` is not), message `bronze tenants are limited to 4 CPUs`. Other tiers have no CPU
  cap.
- Unknown fields are never stored (pruned).
- The object's name must start with `m13-l03-`, message `name must start with m13-l03-`.

**`status`**: a status subresource, with `namespace` (string), `observedGeneration`
(integer), and `conditions` (a list of `metav1.Condition`-shaped objects: `type`, `status`
(`True`/`False`/`Unknown`), `reason`, `message`, `observedGeneration`,
`lastTransitionTime`), merged by `type`. Users can't set status through the main
endpoint; spec changes bump `metadata.generation`, status writes don't.

**Columns**: `kubectl get tns` shows `NAME TEAM TIER READY AGE`, where `READY` is the
`status` of the condition whose `type` is `Ready`.

## Done when

`./verify.sh` prints PASS. It server-side applies your `work/crd.yaml`, checks the CRD
itself, then sends about 20 objects as server-side dry runs (nothing is stored) and checks
each is accepted or refused, with the stored defaults or the required message. Then it
creates one real object, `m13-l03-acme` (with a forged status), and checks the status
split, the immutable `team`, the tier transitions, `generation`, a status write, and the
printed columns. It lists every case that failed, not just the first.

## Rules

- No AI assistance. `kubectl explain customresourcedefinition.spec.versions.schema`, the
  Kubernetes docs on CRDs and CEL, and the tutorial are your references.
- Test as you go with server-side dry runs, as in the tutorial's Try it section. Write in
  `MY-NOTES.md` which check you put in the OpenAPI schema, which in CEL, and why.
- Don't edit `verify.sh`.

## Clean up

```bash
./teardown.sh   # deletes the CRD, and with it every TenantNamespace; leaves work/ alone
```
