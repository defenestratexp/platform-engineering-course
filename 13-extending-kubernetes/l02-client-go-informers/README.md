# l02 client-go: informers, work queues and the controller loop

By the end you can build a controller from client-go's parts: informers and listers for
cheap, cached reads; a rate-limited work queue between events and work; a worker that
reconciles the whole desired state every time; and leader election so two copies don't
fight. You can also say what each part does when the watch drops, the process restarts,
or an event goes missing.

## Why it matters on a platform team

Every operator you will run (cert-manager, Argo CD, external-dns, the cloud provider's
ingress controller) and most you will write are this loop. When one hot-loops and floods
the API server, leaks memory as the cluster grows, misses deletes after a restart, or
writes the same object 50 times a second, the cause is almost always one of the rules in
this lesson. controller-runtime (l04) wraps all of it; you need to know what it wraps to
debug it.

## Concepts

### The loop, and why it is level-triggered

From [f07](../../00-fundamentals/f07-kubernetes-mental-model/): a controller observes
desired state, observes actual state, acts to close the gap, and repeats. The question is
what wakes it up.

- **Edge-triggered**: react to *what changed*. "A Deployment was deleted, so remove its
  line." Cheap, and wrong the first time an event is missed: a restart, a dropped watch, a
  bug. The line stays forever.
- **Level-triggered**: look at *what is*, every time. "These Deployments exist now, so the
  inventory has exactly these lines." Correct after any number of missed events, at the
  price of recomputing.

Kubernetes controllers do both: events **wake** the controller ("something about object X
may have changed"), and the work it then does reads the **whole current state** and
reconciles it. The event is a hint, not an instruction. Write every sync so that running
it twice, or after an hour asleep, gives the same result: that is **idempotent**.

### Informers: list, watch, cache, notify

Watching by hand (l01) means writing resume and relist logic in every program. An
**informer** does it once, and keeps a local copy of every object it watches. Inside a
`SharedIndexInformer`, in order:

1. The **reflector** does list-then-watch against the API server: one list to fill the
   cache, then a watch from the list's `resourceVersion`. It resumes after a dropped
   watch, and relists after a 410.
2. Changes go through a queue of **deltas** (added, updated, deleted, replaced), which
   keeps them in order per object.
3. The **indexer** (the store) is a thread-safe map from key (`namespace/name`) to the
   latest object, with optional indexes ("all Pods on node X").
4. Your **event handlers** are called: `AddFunc(obj)`, `UpdateFunc(old, new)`,
   `DeleteFunc(obj)`.

A **lister** reads from the indexer: `lister.Deployments("shop").List(selector)` or
`.Get("web")` costs no API call at all. That is the point: a controller that reads from
its cache can run its sync loop as often as it likes without touching the API server.

Three details that matter:

- **Resync.** Every *resync period*, the informer calls `UpdateFunc` for every object in
  its cache, with old and new identical. It replays the cache from memory; it does **not**
  relist from the server. It exists to give your sync loop a periodic second chance
  ("level-driven"), and it is why handlers see updates where `old.ResourceVersion ==
  new.ResourceVersion`. Use minutes, not seconds, or zero to turn it off; a short resync
  with a sync that always writes is a self-inflicted load test.
- **Tombstones.** If the watch drops while an object is deleted, the informer only
  notices at the next relist, and it no longer has the final state. `DeleteFunc` then
  receives a `cache.DeletedFinalStateUnknown{Key, Obj}` instead of the object. A handler
  that type-asserts `obj.(*appsv1.Deployment)` without checking panics or silently skips
  the delete.
- **`HasSynced`.** Until the first list has landed, the cache is empty. A controller that
  starts working before `cache.WaitForCacheSync` returns sees "nothing exists" and acts on
  it: creating duplicates, or deleting everything it manages.

### The shared informer factory

An informer is a watch plus a full copy of every object of that type. Two informers for
Pods in one process means two watches and two copies. A
`informers.SharedInformerFactory` hands out **one** informer per type, however many
controllers ask for it; that is how `kube-controller-manager` runs dozens of controllers on
one Pod watch.

```go
factory := informers.NewSharedInformerFactoryWithOptions(cs, 10*time.Minute,
    informers.WithNamespace("shop"),                       // one namespace, not the cluster
    informers.WithTweakListOptions(func(o *metav1.ListOptions) {
        o.LabelSelector = "team=payments"                 // fewer objects, less memory
    }))
deploys := factory.Apps().V1().Deployments()               // registers the informer
deploys.Informer().AddEventHandler(handlers)
factory.Start(ctx.Done())                                  // starts every registered informer
factory.WaitForCacheSync(ctx.Done())
lister := deploys.Lister()
```

Order matters: ask for the informers you need, *then* `Start`. An informer requested
after `Start` isn't running until `Start` is called again. Tweaks (namespaces, selectors)
apply to every informer from that factory, so use a second factory when one type needs a
narrower view. For big objects you don't fully need, `SetTransform` on an informer can
strip fields (managed fields, large annotations) before they are cached.

**Objects in the cache are shared and read-only.** Every lister and handler returns a
pointer into the same store. Modify one and you have corrupted the cache for every
consumer, silently. Before changing anything you got from a lister: `obj.DeepCopy()`.

**The cache lags.** After you create an object, your own lister may not have it for a few
milliseconds. "Not in my cache" right after a create does not mean "doesn't exist": a
second create gets `AlreadyExists`. Treat that as "my cache is behind, retry", not as a
failure.

### The work queue

Handlers run on the informer's goroutine and must return quickly; they should never call
the API. They put a **key** on a queue, and separate workers do the work.
`k8s.io/client-go/util/workqueue` gives a queue with properties a plain channel lacks:

- **De-duplication.** Adding a key that is already waiting does nothing. Fifty events for
  one object before a worker gets to it become one sync.
- **One worker per key at a time.** A key being processed is not handed to a second
  worker. If it is added again meanwhile, it's marked **dirty** and queued again once the
  first worker calls `Done(key)`. So two goroutines never reconcile the same object
  concurrently, and no event is lost while one does.
- **Rate limiting.** `AddRateLimited(key)` re-adds after a per-key delay that grows with
  each failure; `Forget(key)` resets it after success; `NumRequeues(key)` tells you how
  many tries so far. The default controller limiter combines exponential per-item backoff
  (5ms doubling, up to 1000s) with an overall token bucket (10 per second, burst 100).
- **`AddAfter(key, d)`** for "check again in 30 seconds" (a certificate that expires
  later, a job scheduled for 3pm).

The current API is generic: `workqueue.NewTypedRateLimitingQueueWithConfig(
workqueue.DefaultTypedControllerRateLimiter[string](), ...)` gives a
`TypedRateLimitingInterface[string]`. *Programming Kubernetes* and older examples use the
untyped `interface{}` version, now deprecated.

**Keys, not objects.** Queue `namespace/name` strings (`cache.MetaNamespaceKeyFunc`), not
object pointers. By the time a worker picks the key up, the object may have changed again
or been deleted; the worker reads the latest state from the lister. That's also what makes
de-duplication work.

### The worker

```go
func (c *Controller) processNext(ctx context.Context) bool {
    key, shutdown := c.queue.Get()           // blocks until there is work
    if shutdown {
        return false
    }
    defer c.queue.Done(key)                  // always: or the key is stuck forever

    err := c.sync(ctx, key)
    switch {
    case err == nil:
        c.queue.Forget(key)                  // success: reset its backoff
    case c.queue.NumRequeues(key) < 10:
        c.queue.AddRateLimited(key)          // transient: try again, later each time
    default:
        c.queue.Forget(key)                  // give up; the next event or resync retries
        log.Printf("dropping %s: %v", key, err)
    }
    return true
}
```

and `sync` is level-triggered:

1. Read the primary object from the lister. Not found: it was deleted; clean up whatever
   isn't cleaned up by garbage collection, and return nil.
2. Compute the desired state of everything it owns, from listers only.
3. Compare with the actual state (also from listers). **Write only if they differ.** An
   `Update` with identical content is not free: it is an API request and a pass through
   admission, even though the server won't bump `resourceVersion`.
4. On `409 Conflict` (the cache was stale): return the error; the requeue tries again
   against a newer cache.

**Which key does an event map to?** If the controller manages objects of kind A that own
objects of kind B, a B event should enqueue *its owner's* key (from its owner reference or
a label), so the sync for A runs. When every event leads to the same work, as in this
lesson's challenge, every handler can enqueue one fixed key.

### Leader election

Run two copies of a controller for availability and both will reconcile, and fight. Leader
election makes one the leader and the other a hot standby. In client-go
(`tools/leaderelection`), the candidates compete for a **Lease** object
(`coordination.k8s.io/v1`) with optimistic concurrency: the holder renews it every few
seconds; if it stops, another candidate takes over once `LeaseDuration` has passed.

```go
lock := &resourcelock.LeaseLock{
    LeaseMeta:  metav1.ObjectMeta{Name: "inventory-controller", Namespace: ns},
    Client:     cs.CoordinationV1(),
    LockConfig: resourcelock.ResourceLockConfig{Identity: podName},
}
leaderelection.RunOrDie(ctx, leaderelection.LeaderElectionConfig{
    Lock: lock, LeaseDuration: 15 * time.Second, RenewDeadline: 10 * time.Second,
    RetryPeriod: 2 * time.Second, ReleaseOnCancel: true,
    Callbacks: leaderelection.LeaderCallbacks{
        OnStartedLeading: func(ctx context.Context) { run(ctx) },
        OnStoppedLeading: func() { os.Exit(0) },   // lost the lease: stop acting now
    },
})
```

Exit when leadership is lost: a process that keeps reconciling after losing the lease is
exactly the split-brain the lease prevents. A leader that can't renew within
`RenewDeadline` gives up, so a long API-server outage makes every replica step down. The
standbys can still run informers and keep warm caches, which makes a failover fast.

### Seeing what it does

A controller should leave a trail: `record.EventRecorder` writes Kubernetes Events against
the objects it acts on (`kubectl describe` shows them), and the work queue exports depth,
latency and retry metrics through a `workqueue.MetricsProvider`. Log the key and the
decision at each step, not just errors.

## Try it

Watch an informer work: what it delivers at start, on changes, on resync, and on delete.
From this lesson's directory, make a scratch module from the challenge starter's vendored
libraries:

```bash
kubectl create namespace m13-try
mkdir -p /tmp/m13-inf && cp -R challenge/starter/{go.mod,go.sum,vendor} /tmp/m13-inf/
cat >/tmp/m13-inf/main.go <<'EOF'
package main

import (
	"context"
	"fmt"
	"os/signal"
	"syscall"
	"time"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/client-go/informers"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/tools/cache"
	"k8s.io/client-go/tools/clientcmd"
)

func main() {
	rules := clientcmd.NewDefaultClientConfigLoadingRules()
	over := &clientcmd.ConfigOverrides{CurrentContext: "k3d-practice"}
	cfg, err := clientcmd.NewNonInteractiveDeferredLoadingClientConfig(rules, over).ClientConfig()
	if err != nil {
		panic(err)
	}
	cs := kubernetes.NewForConfigOrDie(cfg)
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	f := informers.NewSharedInformerFactoryWithOptions(cs, 15*time.Second, informers.WithNamespace("m13-try"))
	inf := f.Core().V1().ConfigMaps().Informer()
	inf.AddEventHandler(cache.ResourceEventHandlerFuncs{
		AddFunc: func(o any) { fmt.Println("ADD   ", o.(*corev1.ConfigMap).Name) },
		UpdateFunc: func(o, n any) {
			a, b := o.(*corev1.ConfigMap), n.(*corev1.ConfigMap)
			fmt.Printf("UPDATE %s rv %s -> %s resync=%v\n", b.Name, a.ResourceVersion, b.ResourceVersion, a.ResourceVersion == b.ResourceVersion)
		},
		DeleteFunc: func(o any) {
			if t, ok := o.(cache.DeletedFinalStateUnknown); ok {
				fmt.Println("DELETE (tombstone)", t.Key)
				return
			}
			fmt.Println("DELETE", o.(*corev1.ConfigMap).Name)
		},
	})
	f.Start(ctx.Done())
	f.WaitForCacheSync(ctx.Done())
	fmt.Println("synced; cache holds", len(inf.GetStore().List()), "objects")
	<-ctx.Done()
	f.Shutdown()
}
EOF
cd /tmp/m13-inf && GOFLAGS=-mod=vendor go run .
```

In a second terminal:

```bash
kubectl -n m13-try create configmap a --from-literal=x=1
kubectl -n m13-try patch configmap a --type merge -p '{"data":{"x":"2"}}'
kubectl -n m13-try delete configmap a
```

Expect `ADD kube-root-ca.crt` and `synced` at start (the initial list arrives as adds),
then `ADD a`, `UPDATE a rv N -> M resync=false`, `DELETE a`. Leave it running: every 15
seconds each cached object comes through `UpdateFunc` again with `resync=true`, replayed
from the cache without a request to the API server. Stop it with Ctrl-C, then `kubectl delete namespace m13-try` and
`rm -rf /tmp/m13-inf`.

Then read the upstream example: `k8s.io/sample-controller` (`controller.go`) is the
reference layout for everything above, with a custom resource as the primary.

## Common mistakes

- **Edge-triggered logic.** "On delete, remove the line" works until the controller
  restarts during a delete. Then the line is there forever, because no event will ever
  come for it. Recompute from the lister.
- **Acting before the cache syncs.** Empty cache, so "nothing exists, create everything"
  (or "nothing should exist, delete everything").
- **Mutating cached objects.** No error, just a corrupted cache that other code reads.
  `DeepCopy()` first.
- **Writing on every sync.** With a resync period, or with a status that changes every
  time (a timestamp), the controller writes constantly. Compare, then write. Never put a
  "last reconciled at" timestamp in status.
- **Reading from the API instead of the lister** inside sync: every resync becomes a list
  call per object.
- **Forgetting `Done`**: the key is never processed again. **Forgetting `Forget`**: the
  backoff keeps growing across unrelated failures, up to 1000s.
- **Type-asserting in `DeleteFunc`** without handling `cache.DeletedFinalStateUnknown`.
  A panic in the informer goroutine is logged and the event is lost.
- **A separate factory per controller** in the same binary: doubled watches and memory.
- **Treating `AlreadyExists` after a create as fatal.** It usually means the cache is
  behind your own write.
- **Two replicas without leader election.** Both reconcile; with a shared object, you see
  a stream of 409 conflicts and flapping values.

## AWS ↔ GCP

Nothing in the loop changes on EKS or GKE. What changes is scale and limits: a controller
watching every Pod in a 5,000-node cluster holds hundreds of megabytes of cache, so scope
informers by namespace or label selector and strip what you don't need. Both managed
control planes apply API Priority and Fairness; a controller that lists in a loop gets
throttled (429) and slows everything sharing its priority level. Leader-election Leases
behave the same; on GKE regional clusters and EKS alike, keep `LeaseDuration` well above a
control-plane failover (tens of seconds) or every replica steps down during an upgrade.

## Check yourself

1. Your controller's `DeleteFunc` removes the deleted Deployment's line from a ConfigMap.
   What goes wrong, and what is the level-triggered version?
2. You see `UpdateFunc` called every 30 seconds for every object, with no change. Is this a
   problem? What should your sync do with it?
3. Why queue `namespace/name` keys instead of the objects themselves?
4. A burst of 200 events arrives for one object in 50ms. How many times does your sync run,
   and why?
5. Right after creating a ConfigMap, your next sync doesn't see it in the lister and
   creates it again. What happens and how should the controller respond?
6. Leader election: why must a replica stop working as soon as it loses the lease, and what
   object holds the lease?

<details>
<summary>Answers</summary>

1. A missed delete event (restart, dropped watch, panic in a handler) leaves the line
   forever, because nothing will ever trigger its removal. Level-triggered: on any event,
   list the tracked Deployments from the lister and rebuild the whole ConfigMap from that
   list.
2. That's the resync period replaying the cache from memory (old and new have the same
   `resourceVersion`); it costs no API calls. The sync should find nothing to change and
   write nothing. It's only a problem if the sync writes anyway.
3. The object may change again, or be deleted, before a worker gets to it; the worker
   should act on the latest state, which it reads from the lister by key. Keys also make
   de-duplication possible: the same key is queued once.
4. Usually once or twice: the queue de-duplicates a key that is already waiting, and a key
   being processed is only marked dirty and requeued once when `Done` is called.
5. The second create fails with `AlreadyExists` because the cache was behind. The
   controller should treat it as a transient error (requeue), not as a failure, and not
   delete or rename anything; the next sync sees the object.
6. The lease guarantees at most one active reconciler. A replica that lost it may already
   have been replaced by a new leader, so continuing means two writers fighting. The lease
   is a `coordination.k8s.io/v1` `Lease` object, held with optimistic concurrency.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a controller, in plain client-go, that keeps
an `inventory` ConfigMap in step with the Deployments that opt in, survives restarts and
hand edits, and stays silent when nothing changes. The grader counts its API requests.

## Further reading

- *Programming Kubernetes* (Hausenblas & Schimanski), ch. 1 "Introduction" (controllers,
  edge- versus level-triggered, optimistic concurrency), ch. 3 "Basics of client-go"
  (informers, listers, the shared factory, the work queue), ch. 6 "Solutions for Writing
  Operators" (the sample-controller route) and ch. 7 "Shipping Controllers and Operators"
  (leader election, logging, the production checklist). The book uses the untyped work
  queue and context-free signatures.
- *Go for DevOps* (Doak & Justice), ch. 14 (controllers and the reconcile loop).
- client-go packages: <https://pkg.go.dev/k8s.io/client-go/tools/cache>,
  <https://pkg.go.dev/k8s.io/client-go/util/workqueue>,
  <https://pkg.go.dev/k8s.io/client-go/tools/leaderelection>
- The upstream example controller: <https://github.com/kubernetes/sample-controller>
- Writing controllers (upstream contributor guide):
  <https://github.com/kubernetes/community/blob/master/contributors/devel/sig-api-machinery/controllers.md>
- Leases and leader election: <https://kubernetes.io/docs/concepts/architecture/leases/>
