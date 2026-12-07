# l01 Pods from first principles

By the end you can say what a Pod is in kernel terms, predict what its containers share and
what they don't, order work inside a Pod with init containers and native sidecars, attach a
debug container to a running Pod, and find a Pod's processes and namespaces on the node
itself.

## Why it matters on a platform team

Half of the "weird" Pod tickets are about the Pod's shape, not the app: a sidecar that
starts too late and loses the first requests, a migration that ran twice, a log shipper
that keeps a finished Job alive forever, two containers fighting over port 8080. And when
the API says "Running" while users say "down", the answer is usually on the node, where you
need to know what a Pod actually is to look at it.

## Concepts

### Why there is a Pod at all

Kubernetes could have scheduled single containers. It schedules **Pods** instead: a group
of one or more containers that are always placed on the same node, started together, and
given one network identity. The reason is that real programs often come in tight pairs: an
app and a proxy in front of it, an app and a log forwarder reading its files, an app and a
helper that refreshes a certificate it reads from disk. Those pairs need to talk over
`localhost`, share files, and live and die together. Putting them in one container breaks
the "one process tree, one image, one owner" rule; putting them in separate Pods means they
might land on different nodes. The Pod is the unit in between.

Everything above the Pod (Deployment, StatefulSet, DaemonSet, Job) is a controller whose job
is to create Pods from a template. Everything below it (the kubelet, the runtime, CNI) is
about turning one Pod object into processes on one node.

### What a Pod is to the kernel

There is no "pod" in the Linux kernel. There are **namespaces**, each of which gives a group
of processes its own view of one kind of resource, and **cgroups**, which meter and cap what
a group of processes may use. A container is an ordinary process started inside a set of
namespaces and a cgroup. A Pod is a set of containers that deliberately **share some of
those namespaces**:

| Namespace | Shared by the Pod's containers? | Consequence |
|---|---|---|
| network (`net`) | yes | One IP, one port space, one loopback. Two containers can't both listen on `:8080`. They reach each other on `localhost`. |
| IPC (`ipc`) | yes | System V IPC and POSIX shared memory work between containers. |
| UTS (`uts`) | yes | One hostname (the Pod name) for all containers. |
| PID (`pid`) | **no**, unless `shareProcessNamespace: true` | Each container sees only its own processes, and its entrypoint is PID 1. |
| mount (`mnt`) | **no** | Each container has its own root filesystem from its image. Sharing files needs a **volume** mounted into each container. |
| cgroup | per container, nested under one Pod cgroup | Limits apply per container; the Pod cgroup holds the sum (see [l02](../l02-resources-qos/)). |

(Linux namespaces have nothing to do with Kubernetes Namespaces, which are just a name prefix
and a policy boundary in the API.)

### The pause container

Something has to own the shared namespaces, and it can't be one of your containers: if your
app crashed and was restarted, the network namespace would vanish with it and the Pod would
get a new IP. So the runtime first starts a tiny **sandbox** container, usually called the
**pause** container. Its whole program is "sleep forever and reap zombies". It holds the
network, IPC and UTS namespaces open. The CNI plugin then plugs a virtual interface into that
network namespace and gives it the Pod's IP. Only after that are your containers created,
each one *joining* the sandbox's namespaces.

That is why a container restart keeps the Pod IP, and why a Pod whose sandbox can't be set up
(CNI broken, IPs exhausted) sits in `ContainerCreating` with a `FailedCreatePodSandBox`
event: none of your code has run yet.

### Init containers

`spec.initContainers` run **before** any regular container, **one at a time, in the order
listed**, and each must exit 0 before the next starts. If one fails, the kubelet restarts it
(for `restartPolicy: Always` or `OnFailure` Pods) with backoff, and the Pod shows
`Init:0/2`, `Init:Error` or `Init:CrashLoopBackOff`. Typical uses: wait for a dependency,
render a config file into a shared volume, run a schema migration, fix file ownership.

Three properties to remember:

- They see the same volumes as the app, so "produce a file, then exit" is the hand-off
  pattern.
- They can use a different image from the app, so the tools (a database client, `git`)
  don't ship in the app image.
- They run again whenever the Pod is recreated, and can run again in the same Pod if the
  sandbox is rebuilt. Make them **idempotent**: running twice must be harmless.

### Native sidecars

A **sidecar** is a helper that runs alongside the app for the Pod's whole life: a proxy, a
log shipper, a token refresher. For years sidecars were just extra entries in `containers`,
which caused three problems: no start ordering (the app could start before its proxy and
fail its first calls), no stop ordering (the proxy could die before the app finished
draining), and Jobs that never completed because the sidecar never exited.

Kubernetes now has **native sidecars** (stable since v1.33): an entry in `initContainers`
with `restartPolicy: Always`. The kubelet treats it differently from a normal init
container:

1. It starts in its place in the init sequence, but the kubelet **does not wait for it to
   exit**. It moves on to the next init container once the sidecar has **started**, and if
   the sidecar has a `startupProbe`, only once that probe has succeeded.
2. It keeps running for the life of the Pod and is restarted if it exits, whatever the
   Pod's `restartPolicy`.
3. On shutdown it is stopped **after** the regular containers, in reverse order of how the
   sidecars were listed.
4. It doesn't keep a Job alive: once the main containers finish, the sidecars are stopped.

Point 1 is the one people miss. "Started" means the process was launched, not that it is
ready to do its job. If the app must not start until the sidecar can actually serve, give the
sidecar a `startupProbe` that tests for real readiness.

```yaml
spec:
  initContainers:
    - name: fetch-config          # ordinary init container: runs to completion first
      image: busybox:1.36.1
      command: ["sh", "-c", "echo 'mode=live' > /conf/app.conf"]
      volumeMounts: [{ name: conf, mountPath: /conf }]
    - name: proxy                 # native sidecar: started, probed, then left running
      image: nginx:1.27-alpine
      restartPolicy: Always
      startupProbe:
        httpGet: { path: /, port: 80 }
        periodSeconds: 1
        failureThreshold: 30
  containers:
    - name: app                   # starts only after both of the above
      image: busybox:1.36.1
      command: ["sh", "-c", "cat /conf/app.conf; sleep 3600"]
      volumeMounts: [{ name: conf, mountPath: /conf }]
  volumes:
    - name: conf
      emptyDir: {}
```

Sidecar status shows up under `status.initContainerStatuses`, not `containerStatuses`, and a
sidecar's readiness counts toward the Pod's `Ready` condition.

### Ephemeral debug containers

Good production images have no shell. To look inside a running Pod anyway, add an
**ephemeral container**: a temporary container that joins an existing Pod's namespaces. You
can't remove it again (it stays in the spec until the Pod is deleted) and it gets no ports,
probes or resources. `kubectl debug` adds one:

```bash
kubectl debug -it pod/web-abc12 --image=busybox:1.36.1 --target=web -- sh
```

`--target=web` puts the debug container in the **PID namespace of the `web` container**, so
`ps` shows the app's processes and `/proc/<pid>/root` reaches its filesystem. Without
`--target`, you share the network but see only your own processes.

Two other forms are worth knowing: `kubectl debug pod/x --copy-to=x-debug --container=app
--image=...` makes a *copy* of the Pod with changes (for a Pod that crashes too fast to
attach to), and `kubectl debug node/<name> -it --image=...` runs a Pod in the node's host
namespaces with the node's filesystem at `/host`.

### What a Pod looks like on the node

On the node, the kubelet talks to the container runtime (containerd here) through the
**CRI**, and `crictl` is a client for the same API. It shows the two layers the kubelet
manages: **pod sandboxes** and **containers**.

```bash
crictl pods --namespace m05-l01            # sandboxes: one per Pod
crictl ps --pod <sandbox-id>               # containers in that sandbox
crictl inspect <container-id>              # full config, including the host PID
```

From the host PID you can use plain Linux tools. `/proc/<pid>/ns/` holds one symbolic link
per namespace, and two processes are in the same namespace exactly when the links point at
the same `net:[4026532...]` inode. `/proc/<pid>/cgroup` shows which cgroup the process is in.
`nsenter -t <pid> -n <command>` runs a command from the host inside that process's network
namespace, so the node's own `ip` binary can show the Pod's interfaces even when the image has
no tools at all.

In k3d, each "node" is a Docker container, so `docker exec -it k3d-practice-agent-0 sh` is
the equivalent of SSH to a node. On a real node you'd SSH in, or use `kubectl debug node/...`.

## Try it

All of this runs in a scratch namespace on the `practice` cluster.

```bash
kubectl config use-context k3d-practice
kubectl create namespace l01-try
kubectl config set-context --current --namespace l01-try
```

**1. Shared network, separate processes.** Save as `pair.yaml` and apply it:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: pair
spec:
  containers:
    - name: web
      image: nginx:1.27-alpine
    - name: probe
      image: busybox:1.36.1
      command: ["sleep", "3600"]
```

```bash
kubectl apply -f pair.yaml
kubectl wait --for=condition=Ready pod/pair
kubectl exec pair -c probe -- wget -qO- http://localhost:80 | head -3   # nginx, over localhost
kubectl exec pair -c probe -- hostname                                   # "pair"
kubectl exec pair -c probe -- ps                                         # only sleep: no nginx
```

The `probe` container reaches nginx on `localhost` (shared network namespace) but `ps` shows
only its own `sleep` (separate PID namespaces).

**2. Start order, seen in timestamps.** Save as `order.yaml`:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: order
spec:
  initContainers:
    - name: first
      image: busybox:1.36.1
      command: ["sh", "-c", "sleep 3"]
    - name: helper
      image: busybox:1.36.1
      restartPolicy: Always
      command: ["sh", "-c", "sleep 4; touch /tmp/up; sleep 3600"]
      startupProbe:
        exec: { command: ["test", "-f", "/tmp/up"] }
        periodSeconds: 1
        failureThreshold: 10   # the default (3) would kill it before it is up
  containers:
    - name: main
      image: busybox:1.36.1
      command: ["sleep", "3600"]
```

```bash
kubectl apply -f order.yaml
kubectl get pod order -w            # Init:0/2 -> Init:1/2 -> PodInitializing -> Running; Ctrl-C
kubectl get pod order -o jsonpath='{range .status.initContainerStatuses[*]}{.name}{" "}{.state}{"\n"}{end}{range .status.containerStatuses[*]}{.name}{" "}{.state}{"\n"}{end}'
```

`first` shows `terminated` with a `finishedAt`; `helper` shows `running` with a `startedAt`
just after it; `main` starts about four seconds after `helper`, because the kubelet waited
for the startup probe. Delete the `startupProbe` block, recreate the Pod, and `main` starts
within a second of `helper`.

**3. Debug a container that has no shell.** `nginx:1.27-alpine` has a shell, but pretend it
doesn't:

```bash
kubectl debug -it pod/pair --image=busybox:1.36.1 --target=web -- sh
#  inside:  ps          -> nginx master and workers, as PID 1 and children
#           ls /proc/1/root/etc/nginx
#           exit
kubectl get pod pair -o jsonpath='{.spec.ephemeralContainers[*].name}{"\n"}'
```

The ephemeral container is still listed after you exit. It is never removed.

**4. Find the Pod on its node.**

```bash
NODE=$(kubectl get pod pair -o jsonpath='{.spec.nodeName}')
docker exec -it "$NODE" sh
```

Inside the node:

```bash
crictl pods --name pair                         # the sandbox, with its POD ID
crictl ps --name web                            # nginx container, with its POD ID column
CID=$(crictl ps --name web -q | head -1)
PID=$(crictl inspect -o go-template --template '{{.info.pid}}' "$CID")
cat /proc/$PID/cgroup                           # 0::/kubepods/besteffort/pod<uid>/<container-id>
readlink /proc/$PID/ns/net /proc/$PID/ns/pid
CID2=$(crictl ps --name probe -q | head -1)
PID2=$(crictl inspect -o go-template --template '{{.info.pid}}' "$CID2")
readlink /proc/$PID2/ns/net /proc/$PID2/ns/pid  # same net inode, different pid inode
nsenter -t "$PID" -n ip -4 addr show eth0       # the Pod IP, seen with the node's own ip binary
exit
```

The `net:[...]` links match and the `pid:[...]` links differ: the table above, proved from
the kernel. The cgroup path shows the QoS class (`besteffort`, since these containers set no
resources) and the Pod UID, which [l02](../l02-resources-qos/) builds on.

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace l01-try
```

## Common mistakes

- **Two containers on one port.** The second fails with `bind: address already in use`
  and crash-loops; the first is fine. They share one network namespace.
- **Expecting files to be shared without a volume.** Each container has its own root
  filesystem. Writing `/tmp/x` in one is invisible to the other unless `/tmp` is a shared
  `emptyDir`.
- **A sidecar without a startup probe, and an app that needs it.** The kubelet starts the
  app as soon as the sidecar *process* starts. The app's first calls through the proxy fail,
  it exits, and you see one or two restarts on every new Pod.
- **A sidecar in `containers` for a Job.** The Job never completes because the sidecar never
  exits. Make it a native sidecar.
- **Non-idempotent init containers.** "Create the table" fails on the second run with
  `already exists`, and the Pod sits in `Init:CrashLoopBackOff` after any reschedule.
- **Looking for sidecar status in the wrong list.** It's under
  `status.initContainerStatuses`. `kubectl get pod` counts it in the READY column (`2/2`).
- **`kubectl debug` without `--target`.** You get a shell with no view of the app's
  processes and conclude the app isn't running.

## AWS ↔ GCP

Pods behave the same on EKS and GKE. What changes is how you reach the node: on EKS, SSM
Session Manager or SSH to the EC2 instance; on GKE, `gcloud compute ssh` to the node VM,
where Container-Optimized OS has `crictl` but few other tools (`toolbox` gives you more).
`kubectl debug node/...` works on both and needs no cloud access. GKE Autopilot does not let
you reach nodes at all, so ephemeral containers are the only way in.

## Check yourself

1. Two containers in a Pod: can one `kill` the other's process by PID by default? Can it
   connect to the other's port on `127.0.0.1`?
2. Why does the Pod keep its IP when the app container restarts?
3. An init container `migrate` fails twice and then succeeds. What has the app container done
   in that time?
4. What is the difference between a native sidecar with and without a `startupProbe`, as
   far as the main container's start time is concerned?
5. You need to see the process list of a distroless container in a running Pod. What
   command, and why does the flag you add matter?
6. On a node, how do you prove two containers share a network namespace?

<details>
<summary>Answers</summary>

1. Not by default: each container has its own PID namespace, so it can't see the other's
   processes (`shareProcessNamespace: true` changes that). Yes: they share one network
   namespace, so `127.0.0.1` is the same loopback for both.
2. The network namespace belongs to the pause (sandbox) container, not the app. The app
   container rejoins the same sandbox when it is restarted.
3. Nothing. Regular containers aren't created until every init container has exited 0. The
   Pod shows `Init:Error` / `Init:CrashLoopBackOff` meanwhile.
4. Without one, the kubelet starts the next container as soon as the sidecar's process has
   started. With one, it waits until the startup probe succeeds.
5. `kubectl debug -it pod/<pod> --image=busybox:1.36.1 --target=<container> -- sh`.
   `--target` puts the debug container in that container's PID namespace; without it you
   see only the debug container's own processes.
6. Find each container's host PID (`crictl inspect`), then compare
   `readlink /proc/<pid>/ns/net` for both. Same inode, same namespace.

</details>

## Practice more

- [drills/b2-k8s-crashloop](../drills/b2-k8s-crashloop/): a crash loop where `kubectl logs`
  shows nothing at all.
- [drills/b8-k8s-silent-restarts](../drills/b8-k8s-silent-restarts/): restarts with clean
  logs; the evidence is in container status.
- [drills/b14-k8s-write-cronjob](../drills/b14-k8s-write-cronjob/): Pods that must finish,
  and the limits that make them.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 2 "Why the Pod?" and ch. 3 "Let's build a Pod".
- Kubernetes docs: [Pods](https://kubernetes.io/docs/concepts/workloads/pods/),
  [Init containers](https://kubernetes.io/docs/concepts/workloads/pods/init-containers/),
  [Sidecar containers](https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/),
  [Ephemeral containers](https://kubernetes.io/docs/concepts/workloads/pods/ephemeral-containers/),
  [Debug running Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/),
  [Share process namespace between containers](https://kubernetes.io/docs/tasks/configure-pod-container/share-process-namespace/),
  [crictl for debugging nodes](https://kubernetes.io/docs/tasks/debug/debug-cluster/crictl/).
- `man 7 namespaces`, `man 1 nsenter`.
