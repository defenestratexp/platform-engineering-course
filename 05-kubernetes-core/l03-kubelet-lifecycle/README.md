# l03 The kubelet and the pod lifecycle

By the end you can describe what the kubelet does with a Pod from the moment it's bound to the
node until its containers are gone, choose and tune startup, readiness and liveness probes
for a real app, and make a rolling update that callers never notice.

## Why it matters on a platform team

The kubelet is where "my YAML is fine" meets "the users saw errors". Probes that kill slow
starters, readiness that lets traffic in too early, shutdowns that race the load balancer:
each of these causes a small burst of 5xx or connection errors on every deploy. Across a few
hundred services deploying several times a day, that's a constant background of failed
requests that nobody can pin on a single change. Platform teams usually fix it once, in a
shared chart or a policy, which means understanding the mechanism exactly.

## Concepts

### The kubelet's job

The **kubelet** is an agent (a plain binary, usually run by systemd) on every node. It:

- **Registers the node** and keeps it alive: it renews a small `Lease` object in
  `kube-node-lease` every ten seconds or so, and writes the larger Node `status` (capacity,
  allocatable, conditions, images) when it changes or every few minutes. If the lease stops
  being renewed, the node lifecycle controller marks the node `NotReady` and, after the Pods'
  toleration period (300 s by default), evicts them.
- **Runs Pods bound to its node.** It watches the API server for Pods whose `spec.nodeName`
  is itself, plus any **static Pods** it finds in a local directory.
- **Reports back.** Every container state change, probe result and condition ends up in the
  Pod's `status`, written by the kubelet.

It does not run containers itself. It calls a **container runtime** (containerd or CRI-O)
over the **Container Runtime Interface (CRI)**, a gRPC API on a local Unix socket. CRI has two
services: a runtime service (sandboxes, containers, exec, logs, stats) and an image service
(pull, list, remove). The runtime in turn hands each container to a low-level OCI runtime
such as `runc`, which sets up the namespaces and cgroups and starts the process.

### The sync loop

The kubelet is a reconciler, like any controller. For each Pod it repeatedly compares the
desired state (the Pod spec) with what the runtime reports and does the next missing step.
For a new Pod the steps are, roughly:

1. **Admit.** Can this node run it? (Enough allocatable, required node features, no
   conflicting host ports.) A refusal makes the Pod `Failed` with a reason such as
   `OutOfcpu`, which you'll see when something bypasses the scheduler.
2. **Create the Pod cgroup** under the right QoS branch ([l02](../l02-resources-qos/)).
3. **Mount volumes**: wait for attach (for network disks), mount, project Secrets,
   ConfigMaps and the service-account token.
4. **Create the sandbox**: `RunPodSandbox` starts the pause container and the CNI plugin
   gives it an IP ([l01](../l01-pods-first-principles/)).
5. For each init container, then each regular container: **ensure the image** (pull per
   `imagePullPolicy`), **create**, **start**, then run its `postStart` hook if any.
6. **Probe** the running containers and update `status`.
7. **Restart** containers that exit, according to `restartPolicy`, with backoff.
8. **Tear down** when the Pod is deleted (the termination sequence below).

Each failure lands in Pod status and events: `ErrImagePull`/`ImagePullBackOff` at step 5,
`CreateContainerConfigError` (missing ConfigMap key) just before it, `FailedMount` at step
3, `FailedCreatePodSandBox` at step 4.

### Image pulls

`imagePullPolicy` decides when step 5 talks to the registry:

| Policy | Pulls | Default when |
|---|---|---|
| `IfNotPresent` | only if the node doesn't have the image | the tag isn't `latest` |
| `Always` | asks the registry every time a container starts; downloads only changed layers | the tag is `latest` or omitted |
| `Never` | never; fails if the image isn't on the node | never |

`Always` with a tag still lets the tag move under you; pin by digest (`image@sha256:...`) when
you need every replica on the same bits. A failed pull goes to `ErrImagePull`, then
`ImagePullBackOff` with growing waits between attempts. Private registry credentials come from
the Pod's `imagePullSecrets` or its ServiceAccount's.

### Pod phase versus conditions versus container state

Three different status fields, often confused:

- **`status.phase`** is a coarse summary: `Pending` (accepted, not all containers started:
  includes scheduling, pulling, init containers), `Running` (bound, all containers created,
  at least one running or restarting), `Succeeded`, `Failed`, `Unknown` (node unreachable).
  `Running` says nothing about health.
- **`status.conditions`** are the checklist: `PodScheduled`, `PodReadyToStartContainers`
  (sandbox and network are up), `Initialized` (init containers done), `ContainersReady`,
  and `Ready`. **`Ready` is what Services use.**
- **Container state** (`status.containerStatuses[].state`): `waiting` (with a reason like
  `CrashLoopBackOff`), `running`, or `terminated` (exit code, reason). `lastState` holds the
  previous run, which is where an `OOMKilled` or a crash before the restart is recorded.

`kubectl get pods` STATUS shows a mix: the waiting reason if there is one, otherwise the
phase. `CrashLoopBackOff` isn't a phase; it's a container waiting between restarts.

### Probes

The kubelet itself runs three kinds of probe against each container, each with a check (an
`httpGet`, a `tcpSocket`, a `grpc` health call, or an `exec` command that must exit 0) and
the same timing fields: `initialDelaySeconds`, `periodSeconds`, `timeoutSeconds` (default
**1 s**), `failureThreshold` and `successThreshold`.

| Probe | Question | When it fails |
|---|---|---|
| **startupProbe** | Has the app finished starting? | Keeps being retried; after `failureThreshold` failures the container is killed and restarted. **While it hasn't succeeded, liveness and readiness are not run.** |
| **livenessProbe** | Is the app stuck in a way only a restart fixes? | After `failureThreshold` consecutive failures, the container is killed and restarted. |
| **readinessProbe** | Should the app receive traffic right now? | The container is marked not ready, the Pod's `Ready` condition goes `False`, and its endpoints are marked not ready, so Services stop sending to it. Nothing is restarted. |

The rules that follow:

- **No readiness probe means ready as soon as the container starts.** For an app that needs
  15 seconds to listen, that's 15 seconds of refused connections from every Service that
  selects it.
- **Liveness must not cover start-up.** A liveness probe that starts at `initialDelaySeconds`
  races the app's start time; a slow node or a cold cache and the container is killed
  mid-start, starts from scratch, and is killed again. Use a **startupProbe** with a budget
  (`periodSeconds × failureThreshold`) larger than the worst start-up, and keep liveness
  tight for after.
- **Liveness should check the process, not its dependencies.** If liveness fails when the
  database is down, every replica restarts at once and makes the outage worse. Dependencies
  belong in readiness, if anywhere.
- **Mind `timeoutSeconds`.** One second is the default. An app under CPU throttling or GC can
  exceed it, and three slow answers in a row restart a healthy container.

### Restart policy and backoff

`spec.restartPolicy` (`Always` for Deployments; `OnFailure` or `Never` for Jobs) decides
whether the kubelet restarts an exited container. Restarts happen **in place**: same Pod,
same node, same IP, same `emptyDir` volumes; only the container is new and `restartCount`
goes up. Between restarts the kubelet waits with exponential backoff (10 s, 20 s, 40 s ...
up to five minutes), shown as `CrashLoopBackOff`. The backoff resets after a container has
run cleanly for ten minutes.

### Termination, step by step

Deleting a Pod (directly, in a rollout, in a drain or by eviction) starts two things **at
the same time**, and that's the source of most deploy-time errors:

**Path 1, on the node.** The API server sets `deletionTimestamp` and
`deletionGracePeriodSeconds` on the Pod. The kubelet sees it and:

1. runs each container's **`preStop` hook** (an `exec` command, an `httpGet`, or a
   built-in `sleep` action), and waits for it to finish;
2. sends **SIGTERM** to each container's main process (PID 1);
3. waits until the process exits or the **grace period** runs out, then sends **SIGKILL**.

The grace period is `terminationGracePeriodSeconds` (default 30) and it covers *both* the
`preStop` hook and the time after SIGTERM. A 20-second `preStop` with a 10-second grace
period gets killed mid-hook.

**Path 2, in the control plane.** The EndpointSlice controller sees the Pod is terminating
and marks its endpoint not ready (`serving`/`terminating` conditions). Every node's
kube-proxy then sees the EndpointSlice change and rewrites its rules. Ingress controllers and
cloud load balancers do the same, on their own schedule.

Nothing makes path 2 finish before path 1 sends SIGTERM. If the app exits the instant it
gets SIGTERM, there's a window where some nodes still route new connections to a Pod that's
gone: those callers get **connection refused**. The usual fix is to **delay the shutdown on
purpose**: a `preStop` that sleeps for a few seconds (longer than your load balancers take to
notice), and a grace period long enough for the sleep plus the app's own drain. The app
should still handle SIGTERM by finishing in-flight requests and exiting; the sleep just
makes sure no *new* ones are on their way.

A rolling update combines both ends: new Pods must not get traffic before they can serve
(readiness, start-up), and old Pods must not stop serving while traffic is still routed to
them (pre-stop delay, grace period). Get either wrong and each rollout costs you errors.

### Static pods

The kubelet also runs Pods it finds as files in its `staticPodPath` (often
`/etc/kubernetes/manifests`). No API server is involved: that's how kubeadm runs the API
server, scheduler and controller manager themselves. The kubelet publishes a read-only
**mirror Pod** for each so you can see it with `kubectl`, but deleting the mirror Pod does
nothing; you edit or remove the file on the node. (k3s, used by k3d, runs its control plane
inside its own process instead, so you won't find static Pods there.)

## Try it

Use a scratch namespace on the `practice` cluster.

```bash
kubectl config use-context k3d-practice
kubectl create namespace l03-try
kubectl config set-context --current --namespace l03-try
```

**1. Watch the kubelet's steps in events.**

```bash
kubectl run steps --image=nginx:1.27-alpine
kubectl get events --field-selector involvedObject.name=steps --sort-by=.lastTimestamp \
  -o custom-columns=REASON:.reason,FROM:.reportingComponent,MESSAGE:.message
```

Expect `Scheduled` (from `default-scheduler`), then `Pulling`/`Pulled` (or just `Pulled` with
"already present"), `Created`, `Started`, all from the kubelet.

**2. A liveness probe that kills a slow starter, and the fix.** The container takes 12 s to
listen:

```bash
cat > slow.yaml <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: slow
spec:
  containers:
    - name: app
      image: busybox:1.36.1
      command: ["sh", "-c", "sleep 12; mkdir -p /w; echo hi > /w/index.html; exec httpd -f -p 8080 -h /w"]
      livenessProbe:
        httpGet: { path: /, port: 8080 }
        initialDelaySeconds: 3
        periodSeconds: 2
        failureThreshold: 2
EOF
kubectl apply -f slow.yaml
kubectl get pod slow -w          # RESTARTS climbs, then CrashLoopBackOff; Ctrl-C after ~1 min
kubectl describe pod slow | grep -A3 -E 'Last State|Liveness probe failed' | head
```

Now give start-up its own budget: add this under the container and recreate the Pod
(`kubectl delete pod slow` then `kubectl apply -f slow.yaml`):

```yaml
      startupProbe:
        httpGet: { path: /, port: 8080 }
        periodSeconds: 1
        failureThreshold: 30
```

It starts once, about 12 s later, with no restarts.

**3. Readiness removes an endpoint without a restart.**

```bash
kubectl apply -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: { name: rdy }
spec:
  replicas: 2
  selector: { matchLabels: { app: rdy } }
  template:
    metadata: { labels: { app: rdy } }
    spec:
      containers:
        - name: web
          image: nginx:1.27-alpine
          readinessProbe:
            exec: { command: ["test", "-f", "/usr/share/nginx/html/index.html"] }
            periodSeconds: 2
EOF
kubectl rollout status deployment rdy
kubectl expose deployment rdy --port 80
POD=$(kubectl get pod -l app=rdy -o jsonpath='{.items[0].metadata.name}')
kubectl exec "$POD" -- rm /usr/share/nginx/html/index.html
sleep 5
kubectl get pods -l app=rdy                                    # one is 0/1, RESTARTS 0
kubectl get endpointslices -l kubernetes.io/service-name=rdy \
  -o jsonpath='{range .items[*].endpoints[*]}{.targetRef.name}{" ready="}{.conditions.ready}{"\n"}{end}'
```

**4. Watch the termination race.** Delete a Pod and immediately read its endpoint:

```bash
kubectl delete pod "$(kubectl get pod -l app=rdy -o jsonpath='{.items[1].metadata.name}')" --wait=false
kubectl get endpointslices -l kubernetes.io/service-name=rdy \
  -o jsonpath='{range .items[*].endpoints[*]}{.targetRef.name}{" ready="}{.conditions.ready}{" serving="}{.conditions.serving}{" terminating="}{.conditions.terminating}{"\n"}{end}'
```

For a moment the terminating Pod is still listed, `ready=false terminating=true`. Every
consumer of that slice (each kube-proxy, any ingress) learns this on its own schedule. That's
the window a `preStop` delay covers.

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace l03-try
```

## Common mistakes

- **Liveness with `initialDelaySeconds` as a start-up budget.** Works on the laptop, kills
  Pods on a busy node. Use a startup probe.
- **No readiness probe on a server.** Traffic arrives before it listens: `connection
  refused` at every rollout and every restart.
- **Liveness that checks dependencies.** A database blip restarts every replica together.
- **`preStop` longer than the grace period.** The container is SIGKILLed mid-hook;
  `kubectl describe` shows `FailedPreStopHook` or the Pod just vanishes early.
- **Assuming SIGTERM reaches the app.** If PID 1 is a shell script that doesn't `exec` the
  app or trap signals, the app never sees SIGTERM and is SIGKILLed at the end of the grace
  period, losing in-flight work. (A shell as PID 1 ignores SIGTERM unless it sets a trap.)
- **Reading `Running` as healthy.** Check `READY` and the `Ready` condition.
- **`imagePullPolicy: Always` as a fix for a moving tag.** It fetches whatever the tag
  points to now, which may differ between replicas. Pin a digest.

## AWS ↔ GCP

The kubelet behaves the same. What sits on path 2 differs: on EKS, the AWS Load Balancer
Controller registers Pod IPs directly with ALB/NLB target groups (IP mode), and target
deregistration has its own delay, so the `preStop` sleep must cover that too; Pod readiness
gates let the controller hold a Pod un-Ready until the target is healthy. On GKE, container-
native load balancing with NEGs does the same thing with network endpoint groups, also with
readiness gates. In both cases the termination race is longer than in-cluster kube-proxy.

## Check yourself

1. Which component sends SIGTERM to your container, and what has to happen first?
2. A Pod has a startup probe with `periodSeconds: 5, failureThreshold: 12` and a liveness
   probe with `periodSeconds: 10`. The app takes 40 s to start. When does the first liveness
   probe run?
3. A container fails its readiness probe for five minutes. What is its restart count at the
   end?
4. `terminationGracePeriodSeconds: 30`, `preStop` sleeps 25 s, the app takes 10 s to drain
   after SIGTERM. What happens?
5. Why do clients see `connection refused` from a Pod that exits cleanly on SIGTERM, and why
   does a `preStop` sleep help even though it does nothing?
6. What's the difference between `Running` phase and the `Ready` condition?

<details>
<summary>Answers</summary>

1. The kubelet, through the runtime (CRI `StopContainer`). First the API server records the
   deletion, the kubelet notices it, and runs any `preStop` hook to completion.
2. About 40 s in, right after the startup probe first succeeds; liveness and readiness are
   held back until then.
3. Zero. Readiness failures never restart a container; they only remove it from Service
   endpoints.
4. The grace period covers the hook and the drain together: 25 s of sleep leaves 5 s after
   SIGTERM, so the app is SIGKILLed 5 s into a 10 s drain. Raise the grace period to at
   least 35 s plus margin, or shorten the sleep.
5. SIGTERM and the removal of the Pod from endpoints happen in parallel. Until every
   kube-proxy (and load balancer) has updated, new connections can still be routed to the
   Pod; if it has already exited, they're refused. The sleep keeps the app serving until
   routing has caught up, and only then is SIGTERM sent.
6. `Running` means the containers have been created and at least one is running. `Ready`
   means every container passes its readiness check (and readiness gates), so the Pod
   should receive traffic. A Pod can be `Running` and not `Ready` for its whole life.

</details>

## Practice more

- [drills/b4-k8s-probe-timeout](../drills/b4-k8s-probe-timeout/): flapping Ready under load.
- [drills/b2-k8s-crashloop](../drills/b2-k8s-crashloop/): a crash loop with empty logs.
- [drills/b13-k8s-write-deployment](../drills/b13-k8s-write-deployment/): write a Deployment
  whose probes survive a slow start and a node drain.
- [drills/b7-k8s-rollout-stalled](../drills/b7-k8s-rollout-stalled/): a rollout that never
  starts.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 9 "Running Pods: How the kubelet works".
- Kubernetes docs:
  [Pod lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/)
  (phases, conditions, restart policy, termination),
  [Liveness, readiness and startup probes](https://kubernetes.io/docs/concepts/configuration/liveness-readiness-startup-probes/),
  [Configure probes](https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/),
  [Container lifecycle hooks](https://kubernetes.io/docs/concepts/containers/container-lifecycle-hooks/),
  [Images and pull policy](https://kubernetes.io/docs/concepts/containers/images/),
  [Container Runtime Interface](https://kubernetes.io/docs/concepts/architecture/cri/),
  [Static Pods](https://kubernetes.io/docs/tasks/configure-pod-container/static-pod/),
  [Nodes: heartbeats](https://kubernetes.io/docs/concepts/architecture/nodes/#node-heartbeats).
