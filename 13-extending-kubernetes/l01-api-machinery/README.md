# l01 API machinery: groups, versions, kinds, resources, and the rules every client follows

By the end you can read any Kubernetes API URL and say what it addresses, explain the
difference between a kind and a resource and why Go clients care, find out what a cluster
serves through discovery, and write Go that updates objects without losing other people's
writes, applies its own fields without trampling anyone else's, and follows a watch across
a dropped connection.

## Why it matters on a platform team

Every controller, operator, CLI and deploy tool your team writes is an API client, and the
API has rules: optimistic concurrency, field ownership, watch resumption. Tools that ignore
them work in a demo and then, in production, silently undo another team's change, reset an
autoscaler's replica count on every deploy, or miss the one event that mattered. The
libraries in the next three lessons (informers, controller-runtime) are built on exactly
the mechanics in this one; when they misbehave, this is the layer you debug at.

## Concepts

You already have the picture from [f07](../../00-fundamentals/f07-kubernetes-mental-model/)
(one API server, objects with spec and status, controllers, client-side versus server-side
apply) and from [05/l05](../../05-kubernetes-core/l05-etcd-watches/) (`resourceVersion`,
409 Conflict, list-then-watch, 410 Gone, bookmarks, all from `kubectl` and `bash`). This
lesson is the same API seen from Go, plus the parts a program needs that a person at a
terminal never notices.

### The address space: groups, versions, resources

Every object lives at a URL, and the URL is built from a fixed recipe:

```
/api/v1/namespaces/shop/configmaps/settings              core group (no group name)
/apis/apps/v1/namespaces/shop/deployments/web             named group "apps"
/apis/rbac.authorization.k8s.io/v1/clusterroles/view      cluster-scoped: no namespaces/ part
/apis/apps/v1/namespaces/shop/deployments/web/scale       a subresource of one object
/apis/apps/v1/deployments                                 every namespace at once (list/watch)
```

- **API group**: a family of related types with its own release cycle (`apps`, `batch`,
  `networking.k8s.io`, `rbac.authorization.k8s.io`). The original types (Pods, Services,
  ConfigMaps, Namespaces...) predate groups, so they live in the **core** group, whose name
  is the empty string, at `/api/v1` instead of `/apis/<group>/v1`. That's why their
  `apiVersion` is plain `v1` while a Deployment's is `apps/v1`.
- **Version**: `v1alpha1`, `v1beta1`, `v1`. A version is a **representation**, not a place:
  the API server stores each object once (in its *storage version*) and converts on the way
  in and out, so the same Deployment can be read as any version the server still serves.
  Alpha is off by default and may vanish; beta has broken compatibility in the past;
  `v1` stays.
- **Resource**: the lowercase plural in the URL (`deployments`). It names a set of HTTP
  endpoints: the collection and the per-name path under it.
- **Scope**: namespaced resources have a `namespaces/<ns>/` segment; cluster-scoped ones
  (Namespaces, Nodes, ClusterRoles, CRDs) don't.
- **Subresource**: an extra endpoint under one object: `status`, `scale`, `eviction`, and
  for Pods `log`, `exec`, `portforward`, `binding`. RBAC treats them as separate resources
  (`pods/log`, `deployments/scale`), which is how you let a user read logs without letting
  them exec, or let a controller write status without letting it touch spec.

The HTTP verbs map onto API verbs: `GET` is get, list, or watch (with `?watch=true`);
`POST` creates; `PUT` replaces (update); `PATCH` changes part of an object; `DELETE`
deletes one object, or a collection.

### Kind versus resource, GVK versus GVR

A **kind** is the type of an object: the `kind:` field, a singular CamelCase name that
matches a Go struct (`Deployment`, `ConfigMap`, `TenantNamespace`). A **resource** is the
URL name that serves objects of that kind (`deployments`). They come in pairs, and mixing
them up is the classic beginner error in client code:

| | Group-Version-Kind (GVK) | Group-Version-Resource (GVR) |
|---|---|---|
| Example | `apps/v1, Kind=Deployment` | `apps/v1, Resource=deployments` |
| Names | a type (what's in the body) | an endpoint (where to send it) |
| Who needs it | decoding and encoding, the scheme, typed clients | building the URL, the dynamic client |

Turning a GVK into the GVR that serves it is called **REST mapping**. You can't do it by
adding an "s": the plural of `Ingress` is `ingresses`, of `NetworkPolicy` is
`networkpolicies`, and a custom resource's plural is whatever its author chose. The only
reliable source is the server itself, through discovery.

Two kinds have no endpoint of their own at all (`Status`, which every endpoint can return
as an error body, and review types like `AdmissionReview`), and one Go type can serve
several GVKs. Kinds also come in families: `Deployment`, `DeploymentList`, and the
`autoscaling/v1` `Scale` that the `scale` subresource speaks.

### Discovery

**Discovery** is how a client learns what a cluster serves: which groups, which versions,
which resources, their kinds, scope, verbs and short names. It is just more endpoints:

- `/api` and `/apis` list the groups and versions;
- `/apis/apps/v1` lists the resources in one group-version (an `APIResourceList`).

Fetching every group-version used to cost one request each, which is slow on a cluster
with 60 CRD groups. Since Kubernetes 1.30 the **aggregated discovery** document (one request
to `/api` and `/apis` with a special `Accept` header) returns everything at once; kubectl
and current client-go use it automatically. kubectl caches discovery under
`~/.kube/cache/discovery/` for a few minutes, which is why a brand-new CRD can give "the
server doesn't have a resource type" for a moment.

In Go, discovery comes from `k8s.io/client-go/discovery`, and a **RESTMapper**
(`k8s.io/client-go/restmapper`) builds the GVK-to-GVR table from it. Wrap the discovery
client in a memory cache (`discovery/cached/memory`) and use a *deferred* mapper, which
refreshes itself the first time it meets a kind it doesn't know:

```go
dc, _ := discovery.NewDiscoveryClientForConfig(cfg)
mapper := restmapper.NewDeferredDiscoveryRESTMapper(memory.NewMemCacheClient(dc))
m, err := mapper.RESTMapping(schema.GroupKind{Group: "apps", Kind: "Deployment"}, "v1")
// m.Resource is apps/v1 deployments; m.Scope.Name() is "namespace"
```

### Three ways to talk to the API from Go

All three start from a `*rest.Config` (server URL, credentials, TLS, QPS limits), built from
a kubeconfig with `k8s.io/client-go/tools/clientcmd`, or with `rest.InClusterConfig()`
inside a Pod (the mounted service-account token).

1. **The typed clientset** (`k8s.io/client-go/kubernetes`): one method chain per resource,
   Go structs in and out, compile-time checking. `cs.AppsV1().Deployments("shop").Get(ctx,
   "web", metav1.GetOptions{})`. Only the last call does network I/O; the rest picks the
   endpoint. It only knows the built-in types it was compiled with.
2. **The dynamic client** (`k8s.io/client-go/dynamic`): one client for every resource,
   including custom ones it has never heard of. You give it a GVR and get
   `*unstructured.Unstructured` back: the JSON as nested `map[string]any`. Read fields with
   `unstructured.NestedString(obj.Object, "spec", "team")` and friends, which return
   `(value, found, err)`; "not found" and "empty" are different answers. Numbers decode as
   `int64` or `float64`, so the wrong helper returns an error, not a value.
3. **The REST client** (`cs.CoreV1().RESTClient()` or `rest.RESTClientFor`): raw HTTP with
   the auth done for you. For subresources and odd endpoints.

controller-runtime adds a fourth, a single client that takes any typed object and works
out the GVR from its scheme; that's [l04](../l04-operators-controller-runtime/).

Three facts that trip people up:

- **Objects from a typed client have an empty `Kind` and `APIVersion`.** They're only
  filled in on the wire. To find an object's GVK in Go, ask a scheme
  (`scheme.Scheme.ObjectKinds(obj)`), not the struct.
- **Version skew.** client-go is versioned `v0.<minor>.<patch>` to match Kubernetes
  `1.<minor>`: client-go `v0.35.x` is built for 1.35. Keep `k8s.io/client-go`,
  `k8s.io/api` and `k8s.io/apimachinery` on the same version, and within one minor of the
  cluster. *Programming Kubernetes* predates this scheme and shows calls without a
  `context.Context` first argument and without the options struct; current signatures
  are `Get(ctx, name, metav1.GetOptions{})`.
- **Client-side rate limits.** A `rest.Config` defaults to 5 queries per second with a
  burst of 10. A tool that makes hundreds of calls logs "Waited for 1.2s due to client-side
  throttling" and crawls. Raise `cfg.QPS` and `cfg.Burst` deliberately; the server has its
  own limits (API Priority and Fairness) on top.

### Changing objects: update, patch, apply

| Call | HTTP | What the server checks | Under concurrent writers |
|---|---|---|---|
| `Update(obj)` | `PUT` | the `resourceVersion` in `obj` must still be current, or **409 Conflict** | safe: you find out |
| `Patch` JSON merge / strategic merge | `PATCH` | nothing, unless the patch includes `metadata.resourceVersion` | last writer wins |
| `Patch` JSON patch (RFC 6902) | `PATCH` | a `test` operation can assert a value first | safe if you `test` |
| `Apply` (server-side apply) | `PATCH` `application/apply-patch+yaml` | field ownership; **409** if another manager owns a field you set differently | per field |

**Update and 409.** The read-modify-write loop from 05/l05 in Go: read, change the copy you
read, `Update`; on 409 read again and redo the change. client-go has the loop for you:

```go
err := retry.RetryOnConflict(retry.DefaultBackoff, func() error {
    cm, err := cs.CoreV1().ConfigMaps(ns).Get(ctx, name, metav1.GetOptions{})
    if err != nil {
        return err
    }
    cm.Data["owner"] = "platform"       // recompute from what you just read
    _, err = cs.CoreV1().ConfigMaps(ns).Update(ctx, cm, metav1.UpdateOptions{})
    return err                           // a 409 makes RetryOnConflict go round again
})
```

The `Get` must be **inside** the function: retrying an `Update` with the same stale object
fails forever. Check the backoff you pass: `retry.DefaultRetry` gives up after five tries,
which is fine for a controller that will be called again, but not for a CLI that promises
to succeed under heavy contention.

**Server-side apply from Go.** f07 introduced field managers. In Go you send an apply with
`Patch(ctx, name, types.ApplyPatchType, body, metav1.PatchOptions{FieldManager: "my-tool"})`,
or more conveniently `Apply` on the dynamic client (an `*unstructured.Unstructured`) or on
the typed client (an *apply configuration* from `k8s.io/client-go/applyconfigurations`).
The rules:

- `FieldManager` is required, and it is your identity: use a stable, specific name, the
  same on every run. Changing it makes the server treat you as a new manager.
- The body is your **complete intent** for the fields you manage. A field you applied last
  time and leave out this time is **removed**, unless another manager also owns it.
- Never apply a fully populated Go struct. `corev1.ConfigMap{}` marshals zero values and
  empty fields that you would then claim. That is exactly why apply configurations and
  unstructured objects exist: they contain only what you set.
- A conflict comes back as `409` with a `Status` whose causes name the other manager:
  `Apply failed with 1 conflict: conflict with "team-dashboard": .data.shared`. Decide in
  code: drop the field, or set `Force: true` to take it over. Controllers that own a field
  outright (a replica count an autoscaler sets) force; tools that share an object with
  humans usually don't.
- A plain `Update` or merge `Patch` **takes ownership** of every field it changes, removing
  them from other managers. That's how a hand-run `kubectl edit` steals a field from a
  GitOps controller, which then forces it back on its next sync.

### Watches from Go

`cs.CoreV1().ConfigMaps(ns).Watch(ctx, metav1.ListOptions{ResourceVersion: rv,
AllowWatchBookmarks: true})` returns a `watch.Interface`; you `range` over
`ResultChan()` and get `watch.Event{Type, Object}` values: `Added`, `Modified`,
`Deleted`, `Bookmark`, or `Error`. The rules from 05/l05 still hold, now in code:

- **The channel closes** when the server ends the request (watch timeouts of 5-10
  minutes are normal), when a proxy or load balancer drops it, or when the API server
  restarts. Closing is not an error and not the end: watch again from the
  `resourceVersion` of the **last event you handled**. Re-watching from the original
  starting point replays history; re-watching with an empty `resourceVersion` relists the
  current state as synthetic `Added` events. Both are bugs for a consumer that must see
  each change once.
- **Bookmarks** carry only a fresh `resourceVersion`. Ask for them
  (`AllowWatchBookmarks: true`) and record their version, so a quiet watch can resume
  from a recent point instead of one the server has already forgotten.
- **410 Gone** arrives either as the error from `Watch()` or, more often, as an `Error`
  event whose object is a `*metav1.Status` with code 410 and reason `Expired`. Convert it
  with `apierrors.FromObject(ev.Object)` and test `apierrors.IsResourceExpired(err)` or
  `apierrors.IsGone(err)`. No retry of the same version can ever succeed: relist, or tell
  your caller.
- client-go ships `tools/watch.NewRetryWatcher`, which does the resume loop for you. Real
  controllers rarely watch by hand at all: an informer (l02) lists, watches, resumes,
  relists on 410 and caches, all in one.

Newer clusters can also serve the initial list *as* a watch (`sendInitialEvents=true`,
the "streaming list" or WatchList feature), which saves the API server from building one
huge list response for every informer at start-up. client-go's informers use it when the
cluster and client both enable it; your watch code does not change.

### What happens to a request

From [07/l02](../../07-kubernetes-production/l02-admission-and-policy/) you know the path:
authentication (401), authorization (403), mutating admission, schema validation,
validating admission, then the write to etcd with the `resourceVersion` check (409). Two
consequences for client code: a `403` names the verb and resource it was refused
(`cannot patch resource "configmaps" in API group ""`), which tells you exactly which RBAC
rule is missing; and a dry run (`DryRun: []string{metav1.DryRunAll}`) goes through
everything except the final write, which is how you test a change against admission and
validation without making it.

## Try it

Use the k3d `practice` cluster and a scratch namespace.

```bash
kubectl create namespace m13-try
```

**The URL behind a command.** `-v=6` prints each request kubectl makes:

```bash
kubectl -n m13-try get configmaps -v=6 2>&1 | grep Response
# "Response" verb="GET" url="https://.../api/v1/namespaces/m13-try/configmaps?limit=500" status="200 OK"
```

**Discovery by hand.** Which resources does `apps/v1` serve, with which kinds?

```bash
kubectl get --raw /apis/apps/v1 | jq -c '.resources[] | {name, kind, namespaced}' | head -4
# {"name":"controllerrevisions","kind":"ControllerRevision","namespaced":true}
# {"name":"daemonsets","kind":"DaemonSet","namespaced":true}
# {"name":"daemonsets/status","kind":"DaemonSet","namespaced":true}
# {"name":"deployments","kind":"Deployment","namespaced":true}
kubectl api-resources --api-group=networking.k8s.io -o wide
```

Note `daemonsets/status`: subresources are in discovery too, with the kind they speak.

**Field managers.** Two managers on one ConfigMap:

```bash
cat >/tmp/demo.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata: {name: demo}
data: {shared: "one"}
EOF
kubectl -n m13-try apply --server-side --field-manager=alice -f /tmp/demo.yaml
sed -i 's/one/two/' /tmp/demo.yaml
kubectl -n m13-try apply --server-side --field-manager=bob -f /tmp/demo.yaml
# error: Apply failed with 1 conflict: conflict with "alice": .data.shared
kubectl -n m13-try get configmap demo -o yaml --show-managed-fields | sed -n '/managedFields/,/time/p'
```

Now change the same field with a plain patch, and look again: the patch's manager now owns
`.data.shared` with `operation: Update`, and alice no longer owns it at all.

```bash
kubectl -n m13-try patch configmap demo --type merge -p '{"data":{"shared":"x"}}' --field-manager=carol
kubectl -n m13-try get configmap demo -o jsonpath='{.metadata.managedFields}' | jq -c '.[] | {manager, operation}'
```

**A watch that can't be served.** Resource version `1` was compacted long ago:

```bash
kubectl get --raw '/api/v1/namespaces/m13-try/configmaps?watch=1&resourceVersion=1&timeoutSeconds=3'
# {"type":"ERROR","object":{"kind":"Status",...,"message":"too old resource version: 1 (...)","reason":"Expired","code":410}}
```

The HTTP status is 200; the 410 is inside the stream. Your Go code sees it as an `Error`
event, not as an error from `Watch()`.

**Both Go clients in one program.** From this lesson's directory, make a scratch module
that reuses the challenge starter's vendored libraries (so nothing is downloaded), and run:

```bash
mkdir -p /tmp/m13-go && cp -R challenge/starter/{go.mod,go.sum,vendor} /tmp/m13-go/
cat >/tmp/m13-go/main.go <<'EOF'
package main

import (
	"context"
	"fmt"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/tools/clientcmd"
)

func main() {
	rules := clientcmd.NewDefaultClientConfigLoadingRules()
	over := &clientcmd.ConfigOverrides{CurrentContext: "k3d-practice"}
	cfg, err := clientcmd.NewNonInteractiveDeferredLoadingClientConfig(rules, over).ClientConfig()
	if err != nil {
		panic(err)
	}
	ctx := context.Background()

	cs := kubernetes.NewForConfigOrDie(cfg)
	cm, err := cs.CoreV1().ConfigMaps("m13-try").Get(ctx, "demo", metav1.GetOptions{})
	if err != nil {
		panic(err)
	}
	fmt.Printf("typed:   kind=%q rv=%s data=%v\n", cm.Kind, cm.ResourceVersion, cm.Data)

	dyn := dynamic.NewForConfigOrDie(cfg)
	gvr := schema.GroupVersionResource{Version: "v1", Resource: "configmaps"}
	u, err := dyn.Resource(gvr).Namespace("m13-try").Get(ctx, "demo", metav1.GetOptions{})
	if err != nil {
		panic(err)
	}
	fmt.Printf("dynamic: kind=%q rv=%s data=%v\n", u.GetKind(), u.GetResourceVersion(), u.Object["data"])
}
EOF
cd /tmp/m13-go && GOFLAGS=-mod=vendor go run .
# typed:   kind="" rv=... data=map[shared:x]
# dynamic: kind="ConfigMap" rv=... data=map[shared:x]
```

The typed object's `Kind` is empty; the unstructured one keeps whatever JSON came back.

Clean up: `kubectl delete namespace m13-try; rm -rf /tmp/m13-go /tmp/demo.yaml`.

## Common mistakes

- **Building a URL from the kind.** `strings.ToLower(kind) + "s"` works for `Pod` and
  breaks on `Ingress`, `NetworkPolicy`, `Endpoints` and every CRD with a custom plural.
  Map with discovery. Error: `the server could not find the requested resource`.
- **`/apis/core/v1`.** The core group lives at `/api/v1`. 404.
- **Retrying a stale object.** `Update` in a loop without a fresh `Get` gets the same 409
  every time: `Operation cannot be fulfilled on configmaps "counter": the object has been
  modified; please apply your changes to the latest version and try again`.
- **Losing updates with patches.** A merge patch has no precondition, so "read, add one,
  patch" from two processes loses increments without any error at all.
- **Applying a whole struct.** Claims every zero-valued field, then fights every other
  manager over them. Send only your fields.
- **A new field manager name every run** (a hostname, a PID). The object fills up with
  managers, and nothing you stop sending is ever removed.
- **Treating a closed watch channel as the end**, or resuming from the start, or from
  `""`. Either the program stops seeing changes, or it sees some twice.
- **Retrying the same `resourceVersion` after 410.** It will never work. Relist.
- **Branching on `obj.Kind`** for a typed object. It's empty.
- **Mismatched client-go, api and apimachinery versions.** Strange compile errors in
  generated code. Move all three together.

## AWS ↔ GCP

The API is identical on EKS and GKE, so none of the code changes. Getting a `rest.Config`
does: managed clusters put an **exec credential plugin** in the kubeconfig
(`aws eks get-token`, or `gke-gcloud-auth-plugin`), and client-go runs it to get a
short-lived token. That works on a laptop; inside a Pod you use `rest.InClusterConfig()`
and the Pod's service account, and the cloud identity comes from workload identity
([09/l02](../../09-managed-kubernetes-cloud/l02-workload-identity/)). Both providers run
the API server for you, behind their own rate limits: on a big shared cluster, a tool
that lists instead of watching is noticed quickly.

## Check yourself

1. Write the URL for the `status` subresource of a Deployment `web` in namespace `shop`,
   and for the ClusterRole `view`.
2. You have a GVK from a YAML file and want to send it with the dynamic client. What do you
   need, where does it come from, and why can't you compute it yourself?
3. Two copies of a tool each do "get, add one, update" on a ConfigMap, at the same time.
   What does the server do to the second update, and what should the tool do next?
4. Your tool server-side applies `data.region` and `data.tier` as `platform-tool`. The next
   version of the file only has `data.region`. What happens to `data.tier`? What if a human
   had also set `data.tier` with `kubectl apply --server-side`?
5. Your watch loop's channel closes after 7 minutes. What do you do? What if the next
   `Watch` call returns an `Error` event with code 410?
6. Why might a program run fine against a test cluster and log "client-side throttling"
   against production?

<details>
<summary>Answers</summary>

1. `/apis/apps/v1/namespaces/shop/deployments/web/status` and
   `/apis/rbac.authorization.k8s.io/v1/clusterroles/view` (cluster-scoped, so no
   `namespaces/` part).
2. The GVR: the resource name and whether it is namespaced. It comes from discovery,
   through a RESTMapper. Plurals are irregular and custom resources choose their own, so
   only the server knows.
3. The second `Update` carries a `resourceVersion` that is no longer current, so it gets
   409 Conflict and nothing is written. The tool reads the object again, redoes the
   increment on the fresh copy, and updates again (`retry.RetryOnConflict`).
4. It is removed: you stopped claiming a field only you owned. If the human also owned it
   (co-ownership, because they applied the same value), it stays, now owned only by them.
5. Watch again from the `resourceVersion` of the last event (or bookmark) you handled. On
   410, that history is gone: relist to get the current state and a fresh version, or, in
   a tool that promised "every change after X", report that you can't.
6. The client-side limiter (default QPS 5, burst 10) only bites when the tool makes many
   calls; production has far more objects, so the same loop makes far more requests.
   Watch instead of polling, use informer caches, and raise QPS deliberately.

</details>

## The challenge

[challenge/README.md](challenge/README.md): `apitool`, a Go CLI with three subcommands: a
counter bump that never loses a write, a server-side apply for any kind that shares
objects with other field managers, and a watch that survives its connection being cut.

## Further reading

- *Programming Kubernetes* (Hausenblas & Schimanski), ch. 2 "Kubernetes API Basics" (groups,
  versions, kinds, resources, the request path), ch. 3 "Basics of client-go" (clientsets,
  GVK and GVR, REST mapping, the scheme, version skew) and ch. 4 "Using Custom Resources"
  (the dynamic client and unstructured objects). The book predates context-first client-go
  signatures, aggregated discovery and server-side apply; the concepts carry over.
- *Go for DevOps* (Doak & Justice), ch. 14 "Deploying and Building Applications in
  Kubernetes" (kubeconfig, the clientset, calls from Go).
- *Kubernetes Cookbook* (Naik, Goasguen & Michaux), 2nd ed., ch. 15 "Extending Kubernetes"
  (client libraries generated from the API's OpenAPI spec).
- Kubernetes API concepts (URLs, verbs, resource versions, watches, bookmarks, streaming
  lists): <https://kubernetes.io/docs/reference/using-api/api-concepts/>
- API overview and versioning: <https://kubernetes.io/docs/reference/using-api/>
- Server-side apply (managers, conflicts, ownership transfer):
  <https://kubernetes.io/docs/reference/using-api/server-side-apply/>
- Discovery, including aggregated discovery:
  <https://kubernetes.io/docs/concepts/overview/kubernetes-api/#discovery-api>
- client-go packages: <https://pkg.go.dev/k8s.io/client-go> (see `dynamic`, `restmapper`,
  `util/retry`, `tools/watch`)
- API conventions (kinds, resources, subresources, concurrency):
  <https://github.com/kubernetes/community/blob/master/contributors/devel/sig-architecture/api-conventions.md>
