# l04 challenge: the TenantNamespace operator

**Type:** build to a contract. **Time:** 3-4 hours. **Needs:** Go 1.25+, k3d cluster
`practice` (context `k3d-practice`), `kubectl`, `jq`. The operator runs on your machine
(out of cluster) with your kubeconfig. Objects: namespace `m13-l04` (the registry), one CRD
in group `l04.course.example.dev`, and tenant namespaces named `m13-l04-*`.

## The ticket

> **PLAT-671** · Priority: high
>
> The `TenantNamespace` API is approved (l03). Now make it do something. A tenant creates
>
> ```yaml
> apiVersion: l04.course.example.dev/v1alpha1
> kind: TenantNamespace
> metadata: {name: m13-l04-payments}
> spec:
>   team: payments-admins
>   quota: {cpu: "4", memory: 8Gi, pods: 40}
> ```
>
> and gets a namespace with a quota, a default-deny network policy, and admin rights for
> their group. The security team also keeps a registry of every tenant and its group in
> ConfigMap `m13-l04/tenant-registry`; entries must appear when a tenant is created and
> disappear when it is deleted, even if the operator was down at the time. The registry
> also holds entries we add by hand (`legacy-tenant`), which must survive.
>
> People will `kubectl edit` and `kubectl delete` the generated objects; the operator puts
> them back. A tenant with a bad quota must say so in its status, not spin.

This challenge uses its own copy of the CRD (`manifests/crd.yaml`, group
`l04.course.example.dev`, short name `tns4`), so it never collides with your l03 work. It
is deliberately loose about `quota.cpu` and `quota.memory`: your controller is the last
line of defence for objects that got past validation.

## Setup

```bash
./setup.sh      # namespace m13-l04 with tenant-registry, the CRD, starter/ -> work/
cd work
go build ./... && go run .      # runs until Ctrl-C
```

`work/` is a Go module, `example.com/tenant-operator`, laid out like a Kubebuilder project:

| File | |
|---|---|
| `main.go` | the manager (done): scheme, no metrics or leader election, `--context`, `--kubeconfig`, `--registry-namespace` |
| `api/v1alpha1/` | the Go types, scheme registration and deep-copy functions (done; they match the CRD) |
| `internal/controller/tenantnamespace_controller.go` | **yours**: `Reconcile` and `SetupWithManager` (stubs), and the names the contract uses |
| `vendor/` | controller-runtime v0.23 and client-go v0.35 (Kubernetes 1.35), so the build is offline |

## Contract

The doc comment on `Reconcile` is authoritative. For each `TenantNamespace` **X** that
isn't being deleted:

- X carries the finalizer `l04.course.example.dev/registry-cleanup`.
- **Namespace X**, labelled `tenant.course.example.dev/name=X` and
  `course=platform-engineering`, with a controller owner reference to X.
- In namespace X, each with a controller owner reference to X:
  - **ResourceQuota `tenant-quota`**: `spec.hard` exactly `requests.cpu`,
    `requests.memory` and `pods` from `spec.quota`;
  - **NetworkPolicy `default-deny`**: selects every Pod, policy types `Ingress` and
    `Egress`, no rules;
  - **RoleBinding `tenant-admins`**: ClusterRole `edit`, bound to exactly one subject,
    the Group `spec.team`.
- **Registry**: ConfigMap `tenant-registry` in `m13-l04` has `data[X] = spec.team`; other
  keys are left alone.
- **Status**: `status.namespace = X`, `status.observedGeneration = metadata.generation`,
  and condition `Ready=True`, reason `Reconciled`, `observedGeneration` =
  `metadata.generation`.
- **Drift**: a child deleted or edited by hand is put back within seconds.
- **Invalid quantity** in `quota.cpu` or `quota.memory`: condition `Ready=False`, reason
  `InvalidSpec`, a message naming the field (`cpu` or `memory`); `observedGeneration`
  updated; nothing else changed; no retry loop. Fixing the spec makes it Ready.
- **Quiet**: when nothing changes, the operator sends no writes at all.

When X is **deleted**: remove `data[X]` from the registry, then the finalizer. Garbage
collection removes namespace X and everything in it. This must also work when the delete
happened while the operator was stopped.

## Done when

`./verify.sh` prints PASS. It builds `work/` offline on a temporary copy (gofmt and `go
vet` clean), resets the registry and the CRD, and runs your operator through a
**counting proxy** (`operator -> counting proxy -> kubectl proxy -> API server`). It
creates two tenants (one relying on the CRD's defaults), changes a quota, deletes and
edits children, sets an invalid quantity, counts requests during a 12-second quiet
window, fixes the quantity, then **stops your operator**, deletes a tenant (checking the
finalizer holds it) and one of the other tenant's children, **starts it again**, and checks
cleanup, garbage collection and repair. Finally it deletes the last tenant with the
operator running. Most steps allow 20-40 seconds; namespace deletion up to 2 minutes.

## Rules

- No AI assistance. `go doc sigs.k8s.io/controller-runtime/pkg/controller/controllerutil`,
  `go doc sigs.k8s.io/controller-runtime/pkg/builder`, `go doc
  k8s.io/apimachinery/pkg/api/meta`, the Kubebuilder book and the tutorial are your
  references.
- Get one child right end to end (create, own, repair) before writing the others.
- Before writing the invalid-spec handling, return an error for it and watch the log and
  `kubectl get tns4 -w`. Note in `MY-NOTES.md` what you saw.
- Don't edit `verify.sh`, `manifests/`, `main.go`, `deps.go` or `api/`.
- If you leave tenants behind and your operator isn't running, they are held by your
  finalizer: `./teardown.sh` strips it.

## Clean up

```bash
./teardown.sh   # tenants (finalizers stripped), tenant namespaces, the CRD, m13-l04
```
