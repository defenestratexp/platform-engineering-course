# f07 Kubernetes mental model

By the end you can trace a `kubectl apply` from your terminal to a running container, name
the component that makes each decision on the way, and know where that component writes
down what it decided.

## Why it matters on a platform team

Most Kubernetes debugging is the question "which component gave up, and why?" A Deployment
with zero ready pods might have been refused by admission, ignored by the scheduler,
stalled by the kubelet, or simply not selected by a Service. Each of those leaves its
evidence in a different place. If you know the chain, you go straight to the right place.
If you don't, you read YAML and guess.

## Concepts

### One door: the API server

Every component in a cluster, including `kubectl`, the scheduler, the controllers and every
kubelet, talks to one thing: the **kube-apiserver**. No component talks to another directly
to change state. The scheduler doesn't call the kubelet; it writes a field on a Pod through
the API server, and the kubelet, which is watching, notices.

The API server is a REST service over HTTPS. It does four jobs on every request:
**authenticates** the caller, **authorizes** the action, runs **admission** (which may
change or refuse the object) and **validates** it, then **stores** the result. It is the only
component that reads and writes the store.

### etcd: the store

**etcd** is a consistent key/value database. Every object (each Pod, Deployment, Secret,
ConfigMap) is one key, for example `/registry/pods/f07/web-6d4f9c-abcde`, holding the
serialized object. Every write bumps a cluster-wide revision number, which becomes the
object's `metadata.resourceVersion`. Clients use it two ways:

- **Optimistic concurrency.** An update that carries a stale `resourceVersion` is refused
  with `409 Conflict` ("the object has been modified; please apply your changes to the
  latest version"). Nobody holds locks.
- **Watches.** A client can say "send me every change after revision N". This is how every
  component learns about work: they don't poll, they watch.

Lose etcd and you lose the cluster's memory. Containers keep running on the nodes for a
while, but nothing can change and nothing can be restarted correctly.

### Desired state versus observed state

Most objects have two halves:

- **`spec`**: what you want. Written by you (or your pipeline).
- **`status`**: what is true right now. Written by the component responsible for the object.

You never make things happen directly. You record a wish in `spec` and wait for something to
make `status` match. `kubectl apply` returning `deployment.apps/web created` means "your
wish is stored". It does not mean anything is running.

### Controllers and the reconciliation loop

A **controller** is a loop that watches some kinds of object and works to make the world
match their `spec`:

1. Observe: read the desired state (the object) and the actual state (other objects, or the
   outside world).
2. Diff: what's missing, extra or wrong?
3. Act: create, update or delete something through the API server.
4. Record: update `status`, and emit **Events** to explain itself.
5. Repeat on the next change, and also periodically, because the world drifts.

Three properties follow, and they explain a lot of behaviour:

- **Level-triggered, not edge-triggered.** A controller compares whole states rather than
  replaying a list of changes, so a missed notification doesn't matter: the next pass sees
  the difference anyway.
- **Retry forever.** A controller that fails to act logs an event and tries again later,
  with backoff. Nothing "fails permanently" on its own. That is why a broken Deployment sits
  quietly at 0 of 2 instead of erroring out.
- **One job each.** The Deployment controller manages ReplicaSets. The ReplicaSet
  controller manages Pods. The scheduler assigns Pods to nodes. The kubelet runs them. Each
  one only sees its own slice of the problem.

Most built-in controllers run inside one process, the **kube-controller-manager**. The
scheduler is a separate process, and so is the kubelet on each node, but they are all
controllers in this sense.

### Labels and selectors: the glue

A **label** is a key/value pair on an object's metadata (`app: web`). A **selector** is a
query over labels (`app=web,tier=frontend`). Kubernetes uses selectors instead of hard links
almost everywhere:

- A ReplicaSet owns "the pods that match my selector".
- A Service sends traffic to "the ready pods that match my selector".
- A NetworkPolicy, a PodDisruptionBudget and many others pick their targets the same way.

The consequence: **nothing checks that a selector matches anything.** A Service whose
selector has a typo is perfectly valid. It just has no endpoints, and every request to it
fails. A Deployment is stricter: its `spec.selector` must match its own pod template's
labels, or the API server refuses it.

### Ownership: Deployment, ReplicaSet, Pod

A Deployment does not create Pods. The chain is:

```
Deployment  --(Deployment controller)-->  ReplicaSet  --(ReplicaSet controller)-->  Pods
```

- The **Deployment controller** creates one ReplicaSet per version of the pod template.
  It names it after a hash of the template (the `pod-template-hash` label). A rollout means
  scaling the new ReplicaSet up and the old one down, within `maxSurge` and
  `maxUnavailable`.
- The **ReplicaSet controller** keeps the right number of matching Pods. It creates Pods
  from the template and deletes extras.
- Each child carries an **ownerReference** to its parent. The **garbage collector** uses
  those to delete children when the parent goes (cascading deletion), unless you ask it to
  orphan them.

Why this matters for debugging: **when a Pod can't be created at all, there is no Pod to
`describe`.** The error belongs to whoever tried to create it, so it appears as an Event on
the ReplicaSet (`FailedCreate`). People who only look at pods see nothing and conclude
nothing is wrong.

### Services and EndpointSlices

A **Service** gives a stable virtual IP (the ClusterIP) and DNS name to a changing set of
pods. Behind it:

1. The **EndpointSlice controller** watches Services and Pods. For each Service with a
   selector it maintains EndpointSlice objects listing the matching pods' IPs and ports, and
   whether each one is **ready** (from the Pod's `Ready` condition, which readiness probes
   drive).
2. **kube-proxy** on every node watches EndpointSlices and programs the node's packet
   filtering (iptables, nftables or IPVS) so that traffic to the ClusterIP goes to a ready
   endpoint.
3. **Cluster DNS** (CoreDNS) answers `web.f07.svc.cluster.local` with the ClusterIP.

So "the Service doesn't work" splits into questions you can check one at a time: does the
selector match any pods (`kubectl get endpointslices`), are they ready, and does the
`targetPort` match a port the container actually listens on.

## `kubectl apply`, end to end

Here is everything that happens between pressing Enter and a container serving traffic,
for `kubectl apply -f web.yaml` containing one Deployment.

**1. kubectl decides what to send.** `-f` takes a file, a URL, `-` for stdin, or a
directory. A directory means the `.yaml`, `.yml` and `.json` files directly inside it, not
subdirectories, unless you add `-R`. `-k dir/` is different: it runs Kustomize on the
`kustomization.yaml` in that directory and applies the output. Nothing is applied just
because it sits in your current directory.

**2. kubectl parses and checks the objects.** Each YAML document becomes an object. kubectl
needs `apiVersion` and `kind` to know which API endpoint it belongs to, and it uses the
server's discovery information (cached under `~/.kube/cache`) to map the kind to a URL such
as `/apis/apps/v1/namespaces/f07/deployments`. An unknown kind fails here with
`no matches for kind "Deploymnet" in version "apps/v1"`. Field checking is done by the
server: kubectl asks for strict field validation (its default, `--validate=strict`), so
unknown or duplicate fields come back as errors from the API server rather than from a
local schema.

**3. kubeconfig picks the cluster and the credentials.** The current **context** in your
kubeconfig names a **cluster** (API server URL and the CA to trust) and a **user**
(credentials), plus a default namespace. Credentials can be a client certificate, a bearer
token, or an **exec plugin** that fetches a short-lived token (`aws eks get-token`,
`gke-gcloud-auth-plugin`). kubectl opens TLS to the server and verifies its certificate.

**4. The API server authenticates you.** It runs its configured authenticators (client
certificates, bearer tokens, OIDC, webhook token review) until one recognizes the
credential. The result is a **username and groups**. Nothing matched means
`401 Unauthorized`. Kubernetes has no user database; identity is whatever the authenticator
says.

**5. The API server authorizes the request.** The question is "may this user do this verb
on this resource in this namespace?", for example `patch deployments.apps in f07`. **RBAC**
answers it from Roles and ClusterRoles (lists of allowed verbs on resources) bound to users,
groups or service accounts by RoleBindings and ClusterRoleBindings. RBAC only grants; there
are no deny rules. No grant means `403 Forbidden`, with the exact verb and resource in the
message. `kubectl auth can-i patch deployments -n f07` asks the same question.

**6. Mutating admission.** Admission plugins can change the object. Built-in ones fill
defaults (the ServiceAccount plugin, LimitRanger applying default resources), then
**mutating webhooks** (sidecar injectors, defaulting policy engines) can patch it further.

**7. Schema validation.** The API server checks the object against the type's schema and
rules: required fields, value formats, immutable fields, the Deployment selector matching
its template labels. Failure is `422 Unprocessable Entity` with a field path, such as
`spec.template.metadata.labels: Invalid value ... selector does not match template labels`.

**8. Validating admission.** Plugins and policies that can only say yes or no:
**ResourceQuota** (does this fit the namespace's budget?), **Pod Security admission**,
**ValidatingAdmissionPolicy** rules and **validating webhooks** (OPA Gatekeeper, Kyverno).
A refusal here is usually a `403 Forbidden` with the reason in the message.

**9. Persist and respond.** The object is written to etcd, gets a `resourceVersion`, and
the API server returns it to kubectl, which prints `deployment.apps/web created` (or
`configured`, or `unchanged`). **kubectl's work is done.** Everything after this is
asynchronous, and any error from here on will not appear in your terminal.

**10. Controllers react.** The Deployment controller sees a Deployment with no matching
ReplicaSet and creates one, by calling the API server, so steps 4 to 9 run again with the
controller's own identity. The ReplicaSet controller then creates Pods the same way. **This
is where namespace policy usually bites**: a Pod that violates the quota or Pod Security
admission is refused at step 8 *for the ReplicaSet controller*, and the evidence is a
`FailedCreate` event on the ReplicaSet, not an error you ever saw.

**11. The scheduler binds the Pod.** The scheduler watches for Pods with no
`spec.nodeName`. For each one it **filters** the nodes (enough unrequested CPU and memory?
`nodeSelector` and affinity satisfied? taints tolerated? ports and volumes available?) and
**scores** the survivors (spreading, image locality, balance), then writes a **Binding**
that sets `spec.nodeName`. If no node passes the filter, the Pod stays `Pending` and gets a
`FailedScheduling` event that says why for each node, for example
`0/2 nodes are available: 2 node(s) didn't match Pod's node affinity/selector`.

**12. The kubelet runs it.** The kubelet on the chosen node watches for Pods bound to it.
Through the **Container Runtime Interface (CRI)** it asks the runtime (containerd, CRI-O)
to create a **pod sandbox** (the shared network namespace, set up by the CNI plugin, which
gives the Pod its IP), **pull** each image, then **create and start** the containers, init
containers first, in order. Failures here show up as Pod states and events:
`ErrImagePull` then `ImagePullBackOff` for pulls, `CreateContainerConfigError` for a missing
ConfigMap or Secret key, `CrashLoopBackOff` when the process keeps exiting.

**13. Probes.** The kubelet runs the **startup**, **liveness** and **readiness** probes. A
failing liveness probe restarts the container. A failing readiness probe leaves it running
but marks the Pod not `Ready`, which removes it from every Service's endpoints.

**14. Status flows back up.** The kubelet writes Pod status. The EndpointSlice controller
adds the ready Pod to matching Services. The ReplicaSet controller counts ready replicas
into its status, and the Deployment controller rolls that up into the Deployment's status
and `Available` condition. `kubectl rollout status deploy/web` is just a watch on that last
step.

### Client-side apply, server-side apply and field managers

`kubectl apply` is declarative: "make the live object look like this file". The hard part is
deletions. If you remove a field from your file, should apply remove it from the live
object, or did someone else (a controller, another tool) set it?

**Client-side apply** (the default) answers with an annotation. Each apply stores the file
it applied in `kubectl.kubernetes.io/last-applied-configuration`. Next time, kubectl does a
**three-way merge** of last-applied, the live object and your new file: a field that was in
last-applied but not in your file is removed; a field you never set is left alone. kubectl
computes the patch and sends it.

**Server-side apply** (`kubectl apply --server-side`) moves that logic into the API server
and makes ownership explicit. Every field in an object is owned by one or more **field
managers**, recorded in `metadata.managedFields` (`kubectl`, `kube-controller-manager`,
`helm`, `argocd-controller` ...). When you apply, you claim the fields in your file. If
another manager already owns a field you're setting to a different value, the server
refuses with a **conflict** that names the other manager. You either drop the field from
your file, or take ownership with `--force-conflicts`.

The classic case is a HorizontalPodAutoscaler and `spec.replicas`: if your manifest sets
replicas and an autoscaler also manages it, every deploy resets the scale. The fix is to
leave `replicas` out of the manifest. `kubectl get deploy web -o yaml --show-managed-fields`
shows who owns what.

## Try it

Use the k3d `practice` cluster and a scratch namespace:

```bash
kubectl config use-context k3d-practice
kubectl create namespace f07-try
kubectl config set-context --current --namespace f07-try
```

**1. Watch the API calls kubectl makes.**

```bash
kubectl create deployment hello --image=nginx:1.27-alpine --replicas=2 --dry-run=client -o yaml > hello.yaml
kubectl apply -f hello.yaml -v=6 2>&1 | grep -E 'GET|POST|PATCH'
```

Ignore the first GETs for `/openapi/v3` (kubectl reading the server's schema). Then expect a
GET for the Deployment that finds nothing (`404`) and a POST that creates it (`201`). Note
`fieldValidation=Strict` on the POST URL: the server does the field checking.
Run the same apply again: now the GET returns `200` and there is no POST. Nothing changed, so
kubectl sends nothing and prints `unchanged`.

**2. Follow the ownership chain.**

```bash
kubectl get deploy,rs,pods --show-labels
kubectl get rs -o jsonpath='{.items[0].metadata.ownerReferences[0].kind}{"\n"}'
kubectl get pods -o jsonpath='{range .items[*]}{.metadata.name}{" owned by "}{.metadata.ownerReferences[0].name}{"\n"}{end}'
```

**3. Watch reconciliation.** In a second terminal run `kubectl get pods -w`. Then delete a
pod and watch a replacement appear:

```bash
kubectl delete pod "$(kubectl get pods -o name | head -1 | cut -d/ -f2)"
```

**4. Take a pod out of its ReplicaSet with a label change.**

```bash
POD=$(kubectl get pods -l app=hello -o name | head -1)
kubectl label "$POD" app=detached --overwrite
kubectl get pods --show-labels
```

The ReplicaSet no longer selects that pod, so it creates a new one to get back to 2. The
detached pod keeps running with no owner; delete it yourself. Labels are the link.

**5. Endpoints follow readiness and selectors.**

```bash
kubectl expose deployment hello --port 80
kubectl get endpointslices -l kubernetes.io/service-name=hello -o wide
kubectl patch service hello -p '{"spec":{"selector":{"app":"nobody"}}}'
kubectl get endpointslices -l kubernetes.io/service-name=hello -o wide
```

The second listing shows no endpoints. The Service is still "valid".

**6. Server-side apply and managers.**

```bash
kubectl apply --server-side -f hello.yaml
kubectl get deploy hello -o yaml --show-managed-fields | grep -A3 'manager:'
kubectl scale deploy hello --replicas=3
kubectl apply --server-side -f hello.yaml
```

The first server-side apply may report a conflict on fields that client-side apply owned;
if so, read the message, then repeat it with `--force-conflicts`. `kubectl scale`
writes `spec.replicas` through the `scale` subresource, which counts as a separate owner, so
the last apply fails with `Apply failed with 1 conflict: ... .spec.replicas`.

**7. A rejection you can't see from the pod list.** Add a quota that requires CPU limits,
then roll the Deployment:

```bash
kubectl create quota needs-limits --hard=limits.cpu=1
kubectl rollout restart deploy hello
kubectl get pods
kubectl get events --field-selector reason=FailedCreate -o custom-columns=OBJECT:.involvedObject.name,MESSAGE:.message
```

New pods never appear, and the reason is on the new ReplicaSet.

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace f07-try
```

## Common mistakes

- **Treating `created` as "running".** apply returns when the object is stored. Use
  `kubectl rollout status` or `kubectl wait`.
- **Describing pods that don't exist.** When `kubectl get pods` shows nothing, describe the
  ReplicaSet and read its events: `Error creating: pods "web-..." is forbidden: failed
  quota: ...` or `violates PodSecurity "restricted:latest"`.
- **Service selector typos.** No error anywhere; `kubectl get endpointslices` shows no
  endpoints, and clients get connection refused or timeouts.
- **Applying a directory and expecting recursion.** `kubectl apply -f manifests/` skips
  `manifests/base/`. Use `-R`, or `-k` for a Kustomize directory.
- **Editing a field a controller owns.** You set `replicas` by hand; the autoscaler or the
  next GitOps sync puts it back. Find the owner in `managedFields`.
- **Reading 401 and 403 as the same thing.** 401: the server doesn't know who you are
  (expired token, wrong kubeconfig user). 403: it knows exactly who you are and RBAC or
  admission said no.

## AWS ↔ GCP

The model is identical on EKS and GKE; the cloud changes the edges of the chain:

| Step | EKS | GKE |
|---|---|---|
| kubeconfig credential | exec plugin `aws eks get-token` (IAM identity) | exec plugin `gke-gcloud-auth-plugin` (Google identity) |
| Authentication maps to | an IAM principal, mapped to Kubernetes users/groups by access entries (or the older `aws-auth` ConfigMap) | the Google account or service account email |
| Authorization | Kubernetes RBAC, plus EKS access policies | Kubernetes RBAC, plus Google Cloud IAM (either can grant) |
| Control plane | managed; you can't see etcd or the controller manager | managed; same |

## Check yourself

1. `kubectl apply` printed `deployment.apps/web created`, but `kubectl get pods` shows no
   pods at all. Where do you look first, and why there?
2. Which component sets `spec.nodeName` on a Pod, and how does the kubelet find out?
3. A Service has a ClusterIP and DNS resolves, but every request times out or is refused. Name
   three distinct causes you'd check, in order.
4. What is the difference between a 401 and a 403 from the API server?
5. Why does a controller keep retrying forever instead of failing the Deployment?
6. Your manifest sets `replicas: 3` and an HPA scales the Deployment to 8. What happens on the
   next apply, and what's the fix?

<details>
<summary>Answers</summary>

1. The ReplicaSet's events (`kubectl describe rs -l app=web`). If no pods exist, the pod
   creation was refused, and the refusal is recorded against the controller that tried to
   create them, typically by quota or Pod Security admission. If there's no ReplicaSet
   either, look at the Deployment's conditions and events.
2. The scheduler, by writing a Binding through the API server. The kubelet watches the API
   server for Pods whose `spec.nodeName` is its own node.
3. The selector matches no pods (empty EndpointSlices); the pods match but aren't ready
   (endpoints present but not ready: check readiness probes); the `targetPort` doesn't match
   the port the container listens on (endpoints ready, but connections refused). After that:
   NetworkPolicy, then the application itself.
4. 401: authentication failed; the server could not establish who you are. 403: you were
   identified, but authorization (RBAC) or an admission plugin refused the action.
5. Controllers are level-triggered loops; the gap between spec and status might close on its
   own (quota freed, node added, image pushed). The design is to record why it's stuck
   (events, conditions such as `ReplicaFailure` or `Progressing=False`) and keep trying.
6. Client-side apply sets replicas back to 3 because it's in your file; the HPA then scales up
   again, causing churn. Under server-side apply you'd get a conflict on `spec.replicas`.
   Remove `replicas` from the manifest and let the HPA own it.

</details>

## Further reading

- *Kubernetes: Up and Running*, 3rd ed. (Burns, Beda, Hightower, Evenson): ch. 6 "Labels
  and Annotations", ch. 7 "Service Discovery", ch. 9 "ReplicaSets", ch. 10 "Deployments".
- *Programming Kubernetes* (Hausenblas & Schimanski), ch. 1 "Introduction" (controllers and
  the reconciliation loop) and ch. 2 "Kubernetes API Basics".
- Controlling access to the API (authentication, authorization, admission):
  <https://kubernetes.io/docs/concepts/security/controlling-access/>
- Controllers: <https://kubernetes.io/docs/concepts/architecture/controller/>
- Server-side apply and field management:
  <https://kubernetes.io/docs/reference/using-api/server-side-apply/>
- Scheduling framework (filter and score):
  <https://kubernetes.io/docs/concepts/scheduling-eviction/scheduling-framework/>
- EndpointSlices: <https://kubernetes.io/docs/concepts/services-networking/endpoint-slices/>
- Garbage collection and owner references:
  <https://kubernetes.io/docs/concepts/architecture/garbage-collection/>
