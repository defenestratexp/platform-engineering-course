# f10 The troubleshooting method

By the end you have a repeatable way to work any production problem: you define the symptom
precisely, start from the running workload rather than the code, follow the request, change
one thing at a time, and read every error message for exactly what it says.

## Why it matters on a platform team

Platform engineers are the people others call when they're stuck, usually with a vague
report ("it's down", "permissions are broken") and an audience. Skill helps, but method is
what makes you fast and keeps you from making it worse. The rest of this course drills this
method; every break/fix challenge assumes it.

## Concepts

### Step 1: define the symptom precisely

"It's broken" is not a symptom. Before touching anything, write down:

- **What** fails: which request, from which client, to which endpoint.
- **How** it fails: the exact error, status code, or behaviour. Copy it; don't paraphrase.
- **Where**: one pod or all of them, one region, one namespace, one client.
- **Since when**, and **what changed** around then: a deploy, a config change, a node
  rotation, a certificate expiry, a dependency's release.
- **What still works.** This is the half people skip, and it narrows the search fastest. If
  `/healthz` works and `/orders` doesn't, the network and the process are fine.

A precise symptom often contains half the answer. "Requests to `quotes` fail" is a mystery.
"`quotes` returns 503 from the ingress since 09:10, the pod has restarted 14 times, and
the deploy at 09:05 changed only configuration" points at the deploy before you've run a
command.

### Step 2: start from the running workload

The configuration in git is what someone *intended*. The cluster is what is *happening*.
They differ more often than anyone expects: a manual edit, a failed sync, a mutating webhook,
a different branch deployed. So look at the live system first, in this order, from cheap and
broad to narrow and specific:

1. **`kubectl get`**: what exists, and in what state. `kubectl get deploy,rs,pods,svc -o wide`
   in the namespace. Note `READY`, `STATUS`, `RESTARTS` and `AGE`.
2. **`kubectl describe`** on the thing that looks wrong: conditions, the last state of each
   container (with its exit code and reason), probe configuration, and the **Events** at the
   bottom.
3. **Events**: `kubectl get events --sort-by=.lastTimestamp` for the namespace. Events are
   how controllers, the scheduler and the kubelet explain themselves. They expire (an hour
   by default), so look early.
4. **Logs**: `kubectl logs POD` for the current container, and **`kubectl logs POD
   --previous`** for the one that just crashed. In a crash loop the current container has
   often only just started and has nothing to say yet; the evidence is in the previous one.
   Add `-c NAME` for multi-container pods, `--all-containers`, or `-l app=x --prefix` for many
   pods at once.
5. **`kubectl exec`** into a running container to test from the workload's point of view:
   DNS (`getent hosts db`), connectivity (`nc -vz db 5432`, `wget -qO- http://svc/`), the
   files and environment the process actually sees (`env`, `cat /etc/config/app.yaml`).
   Minimal images may lack a shell; `kubectl debug -it POD --image=busybox --target=CONTAINER`
   attaches a debugging container that shares the process namespace.

Only then open the manifests, the Terraform and the application code, with a specific
question in mind ("where does `CACHE_TTL` come from?") rather than to browse.

### Step 3: follow the request path

Every request travels a path, and every hop can fail. For a typical service:

```
client → DNS → load balancer / ingress → Service → EndpointSlice → pod (readiness) →
container port → process → its dependencies (DNS, network, credentials, permissions)
```

Find the **last hop that works** and the **first that doesn't**. Test each hop directly
rather than end to end: resolve the name; hit the Service from inside the cluster; hit one
pod IP; hit `localhost` from inside the pod. Halving the path each time finds the broken
hop in a few steps even on a long chain.

### Step 4: one hypothesis, one change

Write down a single hypothesis that explains **all** of the symptom ("the pod crashes because
`CACHE_TTL` isn't a number"). Decide what you'd see if it were true, then test it, ideally
with something that doesn't change the system (read a log, run `auth can-i`, dry-run a
plan). If you must change something, change **one** thing and observe.

Changing three things at once fails in two ways: when it doesn't work, you don't know which
change made it worse; when it does work, you don't know which change fixed it, and you've
shipped two unnecessary changes that someone else will have to reason about later.

Expect **layered faults**. Fixing one problem often uncovers the next: the crash hid the
permission error, because the process never got far enough to make the call. That's
progress, not failure. Re-read the symptom after each fix; it has changed.

### Step 5: read errors literally

Error messages are precise, and most of the art is believing them. A cheat sheet:

**HTTP status codes**

| Code | It literally means | Look at |
|---|---|---|
| 401 Unauthorized | the server doesn't know who you are | credentials: missing, expired, wrong audience, wrong kubeconfig user |
| 403 Forbidden | it knows who you are, and the answer is no | permissions of **that** identity; the message often names it |
| 404 Not Found | nothing at that path, *or* you aren't allowed to know it exists | the name and namespace; some APIs return 404 (or 403) to hide existence |
| 409 Conflict | someone changed it since you read it | re-read and retry |
| 502 / 503 / 504 from a proxy | the proxy is fine; what's behind it isn't | backends: no endpoints, not ready, timing out |

A detail worth remembering: S3 returns **403 for an object that doesn't exist** if you lack
`s3:ListBucket` on the bucket, so a 403 can be a typo in the key. Cloud Storage says the same
thing in its message: "denied on resource (or it may not exist)".

**Network errors**

| Error | Means | Usually |
|---|---|---|
| connection refused | a host answered with a reset: nothing listening on that port | wrong port, process not started, Service with no endpoints |
| timeout | nothing answered at all | firewall, security group, NetworkPolicy, routing, a dead host |
| `no such host` / NXDOMAIN | the name doesn't exist in DNS | typo, wrong namespace in the name, record not created |
| SERVFAIL, or DNS timeout | the DNS server couldn't answer | DNS itself is broken or unreachable |
| TLS `certificate signed by unknown authority` / `x509: certificate is valid for X, not Y` | the connection works; trust or name doesn't | CA bundle, SNI, wrong hostname |

**Pod states**

| State | Which component | Look at |
|---|---|---|
| `Pending` | scheduler (or a PVC waiting to bind) | `describe pod` events: `FailedScheduling` says why per node |
| No pods at all | admission, refusing the ReplicaSet controller | `describe rs` events: `FailedCreate` (quota, Pod Security, webhooks) |
| `ContainerCreating` for a long time | kubelet: volumes, CNI, secrets | `describe pod` events: `FailedMount`, network setup errors |
| `ErrImagePull` / `ImagePullBackOff` | kubelet and the runtime pulling | image name and tag, registry credentials, network to the registry |
| `CreateContainerConfigError` | kubelet building the container | a referenced ConfigMap, Secret, or **key** inside one doesn't exist |
| `CrashLoopBackOff` | the process keeps exiting | `logs --previous`, and the exit code in `describe` |
| `Running` but `0/1` ready | readiness probe failing | probe config, and the app's logs about why it isn't ready |
| `OOMKilled`, exit code 137 | the kernel killed it at the memory limit | the limit versus actual use |

Exit codes: `1` (or other small numbers) is the application choosing to exit, usually after
logging why; `137` is 128 + 9, SIGKILL (OOM killer, or the kubelet after a grace period);
`143` is 128 + 15, SIGTERM, a normal shutdown request.

### Step 6: write it down

Keep a running log while you work: time, hypothesis, command, result. It costs a minute and
gives you three things: a way back when a theory fails, a handover if someone takes over,
and most of the incident review already written. In a team incident channel it also stops
three people from running the same command.

## A worked example: 403 from cloud storage in a pod

*This is a prose walkthrough, not something to run.*

**The report.** "The invoice service can't read invoices from the bucket since we moved it
to the new cluster. Permissions are broken."

**Define the symptom.** The team's dashboard shows a 5xx rate on `GET /invoices/{id}`, but
`/healthz` is green. One namespace, `billing`, on the new GKE cluster; the old cluster is
fine. Changed: the cluster.

**Start from the workload.** `kubectl get pods -n billing`: running, ready, no restarts. So
this isn't a crash; the process handles requests and fails on some of them. `kubectl logs
deploy/invoice-api -n billing | grep -i error` shows:

```
GET gs://shop-prod-invoices/2026/inv-0001.pdf: 403
gke-nodes@shop-prod.iam.gserviceaccount.com does not have storage.objects.get access to
the Google Cloud Storage object. Permission 'storage.objects.get' denied on resource
(or it may not exist).
```

**Read it literally.** A 403, so the request was authenticated: the problem is
authorization. And the message names the principal: `gke-nodes@...`, the **node** service
account. The service is supposed to run as `invoice-api@shop-prod.iam.gserviceaccount.com`.
The person who reported this was about to grant the bucket role to `invoice-api@`, which
would have changed nothing, because that isn't who's asking.

**One hypothesis.** "The pod isn't using Workload Identity, so it falls back to the node's
identity." What would make that true? Either the Kubernetes service account lacks the
`iam.gke.io/gcp-service-account` annotation, or the pod runs on a node pool without the GKE
metadata server. Test without changing anything:

- `kubectl get sa invoice-api -n billing -o yaml`: the annotation is present.
- `kubectl get pod -n billing -o wide` shows the node; the node's labels show it's in
  `pool-b`. Describing the node pool (with `gcloud container node-pools describe`) shows its
  workload metadata mode is `GCE_METADATA`. **Confirmed**: on that pool, pods get the node's
  identity no matter what the annotation says. The old cluster's pools all ran the GKE
  metadata server; this pool was created by hand with defaults.

**One change.** Enable the GKE metadata server on `pool-b` (through the Terraform that
should own it, then reconcile the hand-made pool). Pods are recreated. The symptom changes:

```
GET gs://shop-prod-invoices/2026/inv-0001.pdf: 403
invoice-api@shop-prod.iam.gserviceaccount.com does not have storage.objects.get access ...
```

**Layered fault.** Progress: the principal is now right. Still a 403, so the identity lacks
the permission. The binding list for the bucket and its project (walk up the hierarchy, see
f09) shows that `invoice-api@` holds `roles/viewer` on the project. Viewer doesn't contain
`storage.objects.get`. On the old cluster it had never mattered, because the old cluster's
node service account was the broad default one and the app had been "working" as that.
Nobody had noticed the workload identity was never wired correctly.

**One change.** Grant `roles/storage.objectViewer` to `invoice-api@` on the bucket (not the
project), remove the now pointless `roles/viewer`, and the 5xx rate drops to zero.

**Write it down.** Two findings for the review: the node pool was created outside Terraform
with a default that silently disables workload identity; and the app had been relying on the
node's over-broad service account for a year. Both are platform fixes, not app fixes: a
policy that every node pool runs the GKE metadata server, and a minimal node service account
so that this kind of reliance fails loudly in testing.

Notice what wasn't needed: reading the application code, or the Terraform for the bucket.
The running workload's own error message named the principal and the permission. The
evidence was in the logs all along.

## Try it

Practise reading states, in a scratch namespace in the `practice` cluster:

```bash
kubectl --context k3d-practice create namespace f10-try

# 1. A pull failure
kubectl --context k3d-practice -n f10-try run pull --image=nginx:does-not-exist
# 2. A missing ConfigMap key
kubectl --context k3d-practice -n f10-try create configmap cfg --from-literal=a=1
kubectl --context k3d-practice -n f10-try run cfgerr --image=busybox:1.36 \
  --overrides='{"spec":{"containers":[{"name":"cfgerr","image":"busybox:1.36","command":["sleep","3600"],"env":[{"name":"B","valueFrom":{"configMapKeyRef":{"name":"cfg","key":"b"}}}]}]}}'
# 3. A crash loop
kubectl --context k3d-practice -n f10-try run crash --image=busybox:1.36 -- sh -c 'echo "about to fail: missing DB_URL"; exit 3'
# 4. Unschedulable
kubectl --context k3d-practice -n f10-try run pending --image=busybox:1.36 \
  --overrides='{"spec":{"nodeSelector":{"disk":"nvme"}}}' -- sleep 3600
```

Wait thirty seconds, then:

```bash
kubectl --context k3d-practice -n f10-try get pods
kubectl --context k3d-practice -n f10-try get events --sort-by=.lastTimestamp
kubectl --context k3d-practice -n f10-try logs crash --previous
kubectl --context k3d-practice -n f10-try describe pod crash | grep -A4 'Last State'
```

For each pod, before looking at events, say which component is stuck and what the event will
say. Expect `ErrImagePull` / `ImagePullBackOff`, `CreateContainerConfigError` (`couldn't
find key b in ConfigMap`), `Error` / `CrashLoopBackOff` with exit code 3 and the log line,
and `Pending` with `didn't match Pod's node affinity/selector`. The statuses alternate as
the kubelet retries: `ErrImagePull` and `Error` are the attempt, the `BackOff` names are the
wait before the next one. If `logs --previous` says it can't retrieve the logs, you caught
the kubelet mid-restart; run it again.

Clean up:

```bash
kubectl --context k3d-practice delete namespace f10-try
```

## Common mistakes

- **Reading the code first.** You'll find something that looks wrong and fix it, and it won't
  be the problem.
- **`kubectl logs` without `--previous` on a crash loop.** You read the logs of a container
  that started two seconds ago, see nothing, and conclude the app is silent.
- **Paraphrasing errors.** "Permission denied" loses the principal, the permission and the
  resource, which were all in the original message.
- **Treating 403 and 404, or refused and timeout, as the same.** Each pair points at a
  different layer.
- **Shotgun fixes.** Restarting, scaling, and editing three values at once. If it recovers, you
  don't know why, and you can't stop it happening again.
- **Granting broad access to make it go away.** `cluster-admin` or `roles/editor` "for now"
  turns an outage into a security finding, and hides the real fault.
- **Stopping at the first fix.** If the symptom changes, you found one fault of possibly
  several. Re-define the symptom and continue.

## Check yourself

1. A pod shows `CrashLoopBackOff` and `kubectl logs` prints nothing. What's your next command?
2. What's the difference between `connection refused` and a timeout, and what does each
   suggest about a Kubernetes Service?
3. A Deployment has 0 pods and no pod events to read. Where is the evidence?
4. Why look at the live cluster before the manifests in git?
5. A pod is `Running` but `0/1`, and the Service returns 503. Which component removed it from
   the Service, and based on what?
6. In the worked example, why would granting the bucket role to `invoice-api@` first have been
   a wasted change?

<details>
<summary>Answers</summary>

1. `kubectl logs POD --previous` (the crashed container's output), then `kubectl describe pod`
   for the exit code and reason under `Last State`.
2. Refused means something answered and said no one is listening on that port; timeout means
   nothing answered. For a Service, refused usually means no ready endpoints or a wrong
   `targetPort`; a timeout points at NetworkPolicy, routing, or a hung backend.
3. On the ReplicaSet (`kubectl describe rs`), as `FailedCreate` events: admission refused the
   controller's pod creation (quota, Pod Security, a webhook). If there's no ReplicaSet, the
   Deployment's conditions and events.
4. Git shows intent; the cluster shows reality. Manual edits, failed syncs, mutating webhooks
   and admission defaults all make them differ, and the symptom comes from reality.
5. The EndpointSlice controller marks the endpoint not ready (kube-proxy then stops sending it
   traffic), based on the pod's `Ready` condition, which the kubelet sets from the readiness
   probe.
6. The error message showed the request came from `gke-nodes@`, not `invoice-api@`. A grant to
   `invoice-api@` couldn't change a request it wasn't making. The identity had to be fixed
   first; only then was the missing role the next, real fault.

</details>

## Further reading

- *Site Reliability Engineering* (Beyer, Jones, Petoff, Murphy), ch. 12 "Effective
  Troubleshooting".
- *Kubernetes: Up and Running*, 3rd ed., ch. 5 "Pods" (health checks and the pod lifecycle).
- Debugging pods: <https://kubernetes.io/docs/tasks/debug/debug-application/debug-pods/>
- Debugging Services: <https://kubernetes.io/docs/tasks/debug/debug-application/debug-service/>
- Pod lifecycle and container states:
  <https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/>
- Ephemeral debug containers (`kubectl debug`):
  <https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/>
- Troubleshooting Cloud Storage access errors: <https://cloud.google.com/storage/docs/troubleshooting>
