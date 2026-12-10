# l04 Operators with controller-runtime

By the end you can write a controller-runtime reconciler that creates and owns child
objects, cleans up state that garbage collection can't reach with a finalizer, reports
progress through status conditions and `observedGeneration`, repairs drift, and refuses
an invalid spec without hammering the API server. You also know what Kubebuilder and
Operator SDK generate for you, how to test an operator, and what to check before running
one in production.

## Why it matters on a platform team

Platform teams turn their runbooks into operators: "a new tenant gets a namespace, a
quota, a default-deny policy and an admin binding" stops being a ticket and becomes a
`TenantNamespace`. Almost every operator in the ecosystem is built on controller-runtime,
so the same patterns (and the same bugs: stuck finalizers, status hot loops, orphaned
children, controllers fighting `kubectl edit`) show up in the third-party operators you
run as well as in the ones you write.

## Concepts

### What an operator is

An **operator** is a controller plus one or more CRDs that encode operational knowledge
about one thing: a database, a certificate, a tenant. The CRD is the interface (l03); the
controller is the knowledge (l02's loop). The term came from CoreOS in 2016 for
application-specific controllers ("how to add a member to an etcd cluster safely"), and
the Operator Framework later described a **capability ladder**: basic install, seamless
upgrades, full lifecycle (backup, restore, failure recovery), deep insights (metrics,
alerts), and autopilot (scaling and tuning itself). Most in-house operators sit on the
first rung or two, and that's fine.

Not every controller is an operator. A controller that labels Pods is a controller; one
that runs PostgreSQL failovers is an operator.

### controller-runtime: what it wraps

`sigs.k8s.io/controller-runtime` packages l02's parts:

| You wrote in l02 | controller-runtime gives you |
|---|---|
| a shared informer factory and listers | the **cache**: informers created on demand for every type you read or watch, shared by every controller in the process |
| a clientset per group, a dynamic client | one **client** for every type in the **scheme**: reads come from the cache, writes go to the API server |
| handlers that enqueue keys | the **builder**: `For`, `Owns`, `Watches`, with **predicates** to filter events |
| a rate-limited work queue and workers | the **controller**: the same queue (keys are `reconcile.Request{NamespacedName}`), the same backoff, one worker per key at a time |
| leader election, signals, metrics | the **manager**: runs controllers, caches, leader election, a metrics endpoint, health probes, webhooks |

You write one method:

```go
func (r *Reconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error)
```

`req` is only a namespace and name: you are not told what happened, only that something
about this object may have changed. That design forces level-triggered code.

The return value decides what happens next:

| Return | Meaning |
|---|---|
| `ctrl.Result{}, nil` | done; reconcile again only when an event arrives |
| `ctrl.Result{}, err` | log the error and requeue with exponential backoff (rate-limited) |
| `ctrl.Result{RequeueAfter: d}, nil` | check again after `d` (a certificate expiring next week) |
| `ctrl.Result{}, reconcile.TerminalError(err)` | log it as an error but **don't** retry: nothing will change until the object does |

(`Result.Requeue: true` still exists but is deprecated in favour of `RequeueAfter`.)

**The client reads from the cache.** `r.Get` and `r.List` cost no API call, but they can
be slightly stale (l02's lag) and they start an informer for that type the first time
they're used, cluster-wide unless you configure the cache. Need a fresh read from the
server? `mgr.GetAPIReader()`. Watching a type in many namespaces costs memory: restrict
the cache in `ctrl.Options{Cache: cache.Options{DefaultNamespaces: ..., ByObject: ...}}`
by namespace or label selector.

### The builder: what triggers a reconcile

```go
ctrl.NewControllerManagedBy(mgr).
    For(&tenancyv1alpha1.TenantNamespace{}).           // events on the primary: enqueue itself
    Owns(&corev1.ResourceQuota{}).                     // events on children: enqueue their controller owner
    Watches(&corev1.Secret{}, handler.EnqueueRequestsFromMapFunc(r.tenantsUsingSecret)).
    WithEventFilter(predicate.GenerationChangedPredicate{}).
    Complete(r)
```

- `For(T)`: reconcile T when T changes.
- `Owns(C)`: when a C changes or is deleted, find its **controller owner reference** and
  reconcile the owner. This is what makes drift repair work: someone deletes your
  ResourceQuota, the delete event maps to the tenant, Reconcile recreates it.
- `Watches(X, mapFunc)`: for relationships that aren't ownership (a tenant that references
  a Secret by name), your function maps an X to the requests it affects.
- **Predicates** drop events before they're queued. `GenerationChangedPredicate` ignores
  updates that don't bump `metadata.generation`: your own status writes, and metadata
  changes. Useful on the primary to avoid reconciling after every status write, but note
  what it also hides: label and annotation changes, and on kinds without the status
  subresource, everything. Never put it on `Owns` for kinds whose spec has no
  generation (ConfigMaps, for example).

### Owner references and garbage collection

An **owner reference** on a child names its owner (`apiVersion`, `kind`, `name`, `uid`).
When the owner is deleted, the **garbage collector** in kube-controller-manager deletes
the children. `controllerutil.SetControllerReference(owner, child, scheme)` sets one with
`controller: true` (at most one controller per object; `Owns` follows it) and
`blockOwnerDeletion: true` (foreground deletion of the owner waits for this child).

Rules the API enforces:

- A **namespaced** owner can only own objects in its **own namespace**. It can't own
  cluster-scoped objects or objects elsewhere. Such a reference can't resolve, so the
  garbage collector treats the owner as absent and may delete the child.
- A **cluster-scoped** owner can own both cluster-scoped and namespaced objects. That's
  why a cluster-scoped `TenantNamespace` can own its Namespace and the objects in it.
- Deletion propagation: **background** (the default for most clients: owner gone at once,
  children deleted after), **foreground** (owner gets a `deletionTimestamp`, children with
  `blockOwnerDeletion` go first, then the owner), **orphan** (children keep running,
  references removed).

Garbage collection is enough when everything you created is a Kubernetes object you can
own. It's not enough when the state is **outside** Kubernetes (a cloud bucket, a DNS
record, a row in a database), or **shared** (one ConfigMap listing every tenant: no single
tenant can own it).

### Finalizers

A **finalizer** is a string in `metadata.finalizers` that blocks deletion. When someone
deletes an object that has finalizers, the API server only sets
`metadata.deletionTimestamp`; the object stays, readable and updatable, until every
finalizer is removed. The controller sees the update, does its cleanup, removes its
finalizer, and then the object is gone.

```go
if !obj.DeletionTimestamp.IsZero() {                 // being deleted
    if controllerutil.ContainsFinalizer(obj, myFinalizer) {
        if err := r.cleanUpOutsideState(ctx, obj); err != nil {
            return ctrl.Result{}, err                  // retry; the object stays
        }
        controllerutil.RemoveFinalizer(obj, myFinalizer)
        return ctrl.Result{}, r.Update(ctx, obj)
    }
    return ctrl.Result{}, nil
}
if controllerutil.AddFinalizer(obj, myFinalizer) {     // true if it wasn't there
    if err := r.Update(ctx, obj); err != nil {
        return ctrl.Result{}, err
    }
}
```

- Add the finalizer **before** creating outside state, so there's never state without a
  finalizer to clean it up.
- Cleanup must be idempotent: it may run several times, and after a restart.
- A finalizer only works while its controller runs. Uninstall the operator first and every
  object with its finalizer is stuck `Terminating`, along with any namespace containing
  one. Removing finalizers by hand (`kubectl patch ... --type json -p
  '[{"op":"remove","path":"/metadata/finalizers"}]'`) unblocks it and skips the cleanup.
- Don't add finalizers for things garbage collection already does.

### Status, conditions and generation

From l03: spec bumps `metadata.generation`; status doesn't. A reconciler should end every
pass by writing what it observed:

```go
meta.SetStatusCondition(&obj.Status.Conditions, metav1.Condition{
    Type: "Ready", Status: metav1.ConditionTrue, Reason: "Reconciled",
    Message: "all children in place", ObservedGeneration: obj.Generation,
})
obj.Status.ObservedGeneration = obj.Generation
```

`meta.SetStatusCondition` only changes `lastTransitionTime` when the status actually
flips, so writing the same condition twice produces an identical object. Write status with
`r.Status().Update(ctx, obj)` (or `Status().Patch`): it goes to the `/status`
subresource. **Compare before writing**: an `Update` or `Patch` with no change is still an
API request, and a reconciler that writes status every pass, with a timestamp that changes
every pass, triggers its own watch and loops forever.

**Invalid input is a status, not an error.** If the spec can't work (a quantity that
doesn't parse, a reference to something that doesn't exist), returning an error requeues
with backoff forever, filling the logs and the API server's queue with retries that
cannot succeed. Set `Ready=False` with a reason like `InvalidSpec` and a message naming
the field, write status once, and return `nil` (or `reconcile.TerminalError`). The next
spec change brings a new event.

### Creating children: CreateOrUpdate or server-side apply

`controllerutil.CreateOrUpdate(ctx, c, obj, mutate)` reads the object (from the cache),
runs your `mutate` function to set the fields you care about, compares, and creates or
updates only if something changed. Inside `mutate`, set only your fields, and set the
owner reference there too. It's simple and works for most children. Watch for:

- **Immutable fields** (a RoleBinding's `roleRef`, a Service's `clusterIP`): set them only
  to the same value, or the update fails.
- **Server-side defaults**: if you replace a whole struct (`svc.Spec = ...`), fields the
  API server defaulted are wiped out, the comparison always differs, and you update on
  every pass.

The alternative is **server-side apply** from l01: `r.Apply(ctx, applyConfig,
client.FieldOwner("tenant-operator"), client.ForceOwnership)` with an apply configuration
that holds only your fields. No read, no compare, and fields other managers set are left
alone. The catch is the same as in l01: a field someone else added (an extra key in your
quota) is not removed by your apply, because you never owned it. Pick per child: apply
when you share the object with others, CreateOrUpdate (replace) when you own all of it.

### Concurrency and conflicts

One key is never reconciled by two workers at once, but different keys are
(`MaxConcurrentReconciles`, default 1). Two tenants touching one shared ConfigMap at the
same time get `409 Conflict`; return the error and let the requeue retry with a fresh
read. A status write can conflict with a user's spec edit for the same reason: they share
a `resourceVersion`.

### Kubebuilder and Operator SDK

You rarely start from an empty `main.go`:

- **Kubebuilder** (Kubernetes SIG API Machinery) scaffolds a project on controller-runtime:
  `kubebuilder init --domain example.com`, then `kubebuilder create api --group tenancy
  --version v1alpha1 --kind TenantNamespace`. You get `cmd/main.go` (the manager),
  `api/v1alpha1/*_types.go` (your types with markers), `internal/controller/` (a
  `Reconcile` stub), and `config/` (Kustomize for the CRD, RBAC, the Deployment,
  metrics). `make manifests` runs controller-gen to produce the CRD and RBAC from markers,
  `make generate` the deep-copy code, `make install` applies the CRDs, `make run` runs the
  manager on your laptop against your kubeconfig, `make deploy IMG=...` deploys it.
- **Operator SDK** (Operator Framework) uses Kubebuilder's scaffolding for Go operators
  and adds OLM packaging (bundles, the Operator Lifecycle Manager), scorecard tests, and
  operators written as Helm charts or Ansible roles.

*Programming Kubernetes* ch. 6 builds one operator three ways (sample-controller,
Kubebuilder v1, Operator SDK v0.6). The tooling has changed completely since (no `dep`, no
`operator-sdk up local`, Go modules everywhere, `Reconcile` takes a context), but the
point stands: the `Reconcile` body is the same whichever scaffold you use.

This lesson's challenge has the scaffolding written out by hand (types, deep-copy, CRD,
`main.go`) so you can see every piece, and so it builds offline.

### RBAC: what the operator may do

`// +kubebuilder:rbac:groups=core,resources=namespaces,verbs=get;list;watch;create;update;patch;delete`
markers on the reconciler become a ClusterRole. Review it like any other privilege: an
operator is part of your control plane. The usual red flags: read on every Secret (that
is every credential in the cluster), write on admission webhook configurations, `create`
on CRDs, `escalate` or `bind` on roles. Running the operator locally with `make run` uses
*your* kubeconfig and hides missing permissions; test in-cluster with its own service
account before you ship.

A tenant operator that creates RoleBindings needs to hold every permission it grants
(`edit` here), or the `bind` verb on that ClusterRole; RBAC refuses escalation otherwise
([07/l01](../../07-kubernetes-production/l01-multi-tenancy-and-rbac/)).

### Testing

- **Unit tests** with the fake client (`sigs.k8s.io/controller-runtime/pkg/client/fake`):
  fast, no cluster, good for branching logic. It doesn't run admission, defaults, or
  garbage collection.
- **envtest** (`sigs.k8s.io/controller-runtime/pkg/envtest`) starts a real `etcd` and
  `kube-apiserver` (binaries fetched with `setup-envtest`) for each test run: real
  validation, CRDs, CEL, status subresources, conflicts. There is no
  kube-controller-manager, so **no garbage collection** and namespaces never finish
  deleting; test GC behaviour elsewhere.
- **End to end** on a throwaway kind or k3d cluster in CI: install the CRDs, deploy the
  operator image, drive it with real objects. This lesson's challenge is graded this way.

### Running it in production

From *Programming Kubernetes* ch. 7, updated: a Deployment with two replicas and leader
election on; liveness and readiness probes (keep liveness cheap; an API-server blip
shouldn't restart every operator); metrics scraped (controller-runtime exports reconcile
counts, durations, errors and work-queue depth out of the box); a dedicated service
account with reviewed RBAC; CRDs installed by a separate, privileged step (Helm's `crds/`
directory installs but never upgrades them); and the conversion and admission webhooks,
if any, treated as part of the control plane, with a PodDisruptionBudget and a priority
class.

## Try it

**Garbage collection**, with nothing but kubectl. A ConfigMap that owns another:

```bash
kubectl create namespace m13-try
kubectl -n m13-try create configmap owner --from-literal=role=owner
uid=$(kubectl -n m13-try get configmap owner -o jsonpath='{.metadata.uid}')
cat <<EOF | kubectl -n m13-try apply -f -
apiVersion: v1
kind: ConfigMap
metadata:
  name: dependent
  ownerReferences:
  - apiVersion: v1
    kind: ConfigMap
    name: owner
    uid: $uid
    controller: true
    blockOwnerDeletion: true
data: {role: dependent}
EOF
kubectl -n m13-try delete configmap owner
sleep 3; kubectl -n m13-try get configmaps     # dependent is gone too
```

**A finalizer** holding an object:

```bash
kubectl -n m13-try create configmap guarded --from-literal=x=1
kubectl -n m13-try patch configmap guarded --type merge -p '{"metadata":{"finalizers":["example.com/cleanup"]}}'
kubectl -n m13-try delete configmap guarded --wait=false
kubectl -n m13-try get configmap guarded -o jsonpath='{.metadata.deletionTimestamp} {.metadata.finalizers}{"\n"}'
# 2026-...Z ["example.com/cleanup"]                  <- still there, marked for deletion
kubectl -n m13-try patch configmap guarded --type merge -p '{"data":{"x":"2"}}'    # still writable
kubectl -n m13-try patch configmap guarded --type json -p '[{"op":"remove","path":"/metadata/finalizers"}]'
kubectl -n m13-try get configmap guarded      # NotFound: the last finalizer released it
kubectl delete namespace m13-try
```

**The starter operator.** Run the challenge's `setup.sh`, then `cd challenge/work && go
run .` and, in another terminal, create a tenant:

```bash
cat <<'EOF' | kubectl apply -f -
apiVersion: l04.course.example.dev/v1alpha1
kind: TenantNamespace
metadata: {name: m13-l04-demo}
spec: {team: demo-team}
EOF
kubectl get tns4 m13-l04-demo -o yaml      # the CRD's defaults are filled in
```

The operator logs `reconcile: not implemented yet` with the request's name and an empty
namespace (the kind is cluster-scoped). Edit the tenant (`kubectl edit tns4
m13-l04-demo`) and watch another reconcile arrive. Delete it before you implement
anything, or it will be held by your finalizer later: `kubectl delete tns4 m13-l04-demo`.

## Common mistakes

- **Returning an error for `NotFound`** on the primary: it was deleted; requeueing it
  forever does nothing. `client.IgnoreNotFound(err)`.
- **No owner reference** on a child: it's never garbage collected, and `Owns` never maps
  its events back, so drift isn't repaired.
- **A namespaced owner for a cluster-scoped or cross-namespace child**: the reference
  can't resolve, and the garbage collector may delete the child soon after you create it.
- **A finalizer that is never removed** (cleanup that always fails, or the operator
  uninstalled): objects and their namespaces stuck `Terminating`.
- **Status written on every pass**, or with a timestamp: the operator reconciles itself
  in a loop, visible as constant writes and climbing `resourceVersion`s.
- **Errors for invalid specs**: exponential retries forever. Report a condition instead.
- **`GenerationChangedPredicate` everywhere**: deletes still arrive, but label changes,
  finalizer changes and owned objects without generations stop triggering reconciles.
- **Replacing whole specs of children** in `CreateOrUpdate`: wipes server defaults and
  updates on every pass. Set fields, not structs.
- **Changing an immutable field** (`roleRef`): every update fails with `cannot change
  roleRef`; delete and recreate instead.
- **Running two replicas without leader election**: both reconcile, and fight over status.
- **Testing GC or namespace deletion in envtest**: there's no garbage collector there.

## AWS ↔ GCP

Operators run the same on EKS and GKE; what differs is what they manage. Cloud resources
have their own operators (ACK on AWS, Config Connector on GCP, Crossplane on both), so an
in-house operator usually composes them: a `TenantNamespace` that also creates a GCP
service account through Config Connector, or an IAM role through ACK, and waits for their
`Ready` conditions. On GKE Autopilot and EKS with Fargate, you can't run privileged
operators or install some webhooks; check before you design around one. Both clouds' API
servers apply priority and fairness to your operator's requests like any other client.

## Check yourself

1. Your Reconcile is called for `m13-l04-alpha`, but the Get returns NotFound. What
   happened, and what do you return?
2. Why does deleting a tenant's ResourceQuota trigger a reconcile of the tenant, and what
   would stop it from doing so?
3. The tenant registry is one ConfigMap shared by all tenants. Why can't garbage
   collection clean up a tenant's entry, and what does?
4. A user sets `quota.cpu: lots`. Show two ways to handle it in Reconcile, and say why one
   of them is wrong.
5. After you deploy, `kubectl get tns4` shows `Ready=True` for a tenant you just edited.
   How can a client tell whether that refers to the new spec?
6. Your operator works with `make run` but fails with `forbidden` once deployed. Why?

<details>
<summary>Answers</summary>

1. The object was deleted (and had no finalizer of ours left, or never had one). Return
   `ctrl.Result{}, nil`: children go through garbage collection, and there is nothing
   left to do.
2. `Owns(&corev1.ResourceQuota{})` maps the quota's delete event through its controller
   owner reference to the tenant. Without the owner reference (or without `Owns`), nothing
   connects the event to the tenant, and the quota stays missing until something else
   triggers a reconcile.
3. A child can only be garbage collected when its owners are all gone, and the registry
   belongs to every tenant (and isn't something you'd delete anyway). A finalizer on each
   tenant holds its deletion until the controller has removed that tenant's key.
4. Return an error: the request is retried with exponential backoff forever, though no
   retry can succeed. Or set `Ready=False` with reason `InvalidSpec`, write status once
   and return nil (or `reconcile.TerminalError`): the user sees the problem in `kubectl
   get` and the next spec change brings a new reconcile. The second is right.
5. Compare the condition's (and status's) `observedGeneration` with
   `metadata.generation`. Equal means the controller has acted on the current spec.
6. Locally it used your kubeconfig (probably cluster-admin). Deployed, it uses its
   service account's RBAC, generated from markers that are missing a resource or verb, or
   it lacks the permissions needed to grant `edit` in a RoleBinding.

</details>

## The challenge

[challenge/README.md](challenge/README.md): implement the `TenantNamespace` operator with
controller-runtime: namespace, quota, default-deny policy and admin binding, all owned;
a shared registry cleaned up through a finalizer; status conditions with
`observedGeneration`; drift repair; and a quiet refusal of invalid specs, graded across a
restart.

## Further reading

- *Programming Kubernetes* (Hausenblas & Schimanski), ch. 6 "Solutions for Writing
  Operators" (sample-controller, Kubebuilder, Operator SDK; owner references; the
  reconcile loop) and ch. 7 "Shipping Controllers and Operators" (packaging, RBAC,
  leader election, testing, observability). Its tool versions (Kubebuilder v1, Operator
  SDK v0.6, `dep`, v1beta1 CRDs) are long gone; the reconcile patterns are not.
- *Go for DevOps* (Doak & Justice), ch. 14 (an operator with Kubebuilder: finalizers,
  status, the reconcile pattern for external resources).
- The Kubebuilder book (tutorial, markers, testing with envtest): <https://book.kubebuilder.io/>
- controller-runtime: <https://pkg.go.dev/sigs.k8s.io/controller-runtime> (see `pkg/builder`,
  `pkg/controller/controllerutil`, `pkg/predicate`, `pkg/reconcile`, `pkg/envtest`)
- Garbage collection and owner references:
  <https://kubernetes.io/docs/concepts/architecture/garbage-collection/>
- Finalizers: <https://kubernetes.io/docs/concepts/overview/working-with-objects/finalizers/>
- Operator pattern: <https://kubernetes.io/docs/concepts/extend-kubernetes/operator/>
- Operator SDK and the capability levels: <https://sdk.operatorframework.io/>
