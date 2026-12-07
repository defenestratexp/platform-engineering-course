# l02 Resources, cgroups, QoS and eviction

By the end you can say exactly what a container's `requests` and `limits` turn into on the
node, tell CPU throttling from an out-of-memory kill by the evidence each leaves, predict a
Pod's QoS class and what it buys, explain how the kubelet chooses Pods to evict, and size a
workload so it fits a namespace quota through a rolling update.

## Why it matters on a platform team

Requests and limits are where cost, reliability and fairness meet. Set requests too high and
you pay for idle nodes; too low and Pods land on nodes that can't actually run them. Set
memory limits too low and services die with exit code 137 and clean logs; set CPU limits too
low and latency climbs while dashboards show the node idle. Most "the cluster is flaky"
complaints from app teams turn out to be one of those, and the platform team is expected to
read the evidence and say which.

## Concepts

### Two different jobs: scheduling and enforcement

A container's `resources` block has two halves, and they are used by different components at
different times:

```yaml
resources:
  requests: { cpu: 250m, memory: 128Mi }   # used by the scheduler, and for CPU share
  limits:   { cpu: 500m, memory: 256Mi }   # enforced by the kernel on the node
```

- **Requests are a reservation.** The scheduler adds up the requests of every Pod on a node
  and only places a new Pod where its requests fit in the node's **allocatable** capacity.
  It never looks at actual usage. A node at 5% CPU can refuse a Pod because its requests are
  fully booked, and a node at 95% can accept one because its Pods requested little.
- **Limits are a ceiling.** The kubelet passes them to the runtime, which writes them into
  the container's cgroup. The kernel enforces them, all the time, whether or not the node is
  busy.

Units: CPU is in cores, so `250m` is a quarter of a core and `1` is a whole one. Memory is in
bytes with binary suffixes: `128Mi` is 128 × 2²⁰ bytes. `128M` (decimal megabytes) is
smaller, and mixing them up is a classic.

**Allocatable** is the node's capacity minus what's held back for the OS and the kubelet
(`systemReserved`, `kubeReserved`) and the hard eviction threshold. `kubectl describe node`
shows both, and an "Allocated resources" table of the requests and limits already placed
there.

### What the kernel sees: cgroup v2

Every container runs in a **cgroup** (control group): a directory under `/sys/fs/cgroup`
whose files set and report resource use for the processes in it. Current nodes use
**cgroup v2**, one tree for all controllers. The kubelet builds the tree in layers:

```
/sys/fs/cgroup/kubepods/                    all Pods (allocatable lives here)
  burstable/                                one subtree per QoS class ...
    pod<uid>/                               one cgroup per Pod (sum of its containers)
      <container-id>/                       one per container
  besteffort/
    pod<uid>/...
  pod<uid>/                                 ... except Guaranteed Pods, directly under kubepods
```

(With the systemd cgroup driver the names become `kubepods-burstable-pod<uid>.slice` and so
on; the shape is the same.)

The fields map to files like this:

| Field | cgroup v2 file | What the kernel does with it |
|---|---|---|
| `requests.cpu` | `cpu.weight` | **Proportional share under contention.** When CPUs are busy, runnable cgroups get CPU time in proportion to their weights. When CPUs are idle, weight does nothing: anyone can use spare time. |
| `limits.cpu` | `cpu.max` (`<quota> <period>`) | **Hard cap per period.** `50000 100000` means 50 ms of CPU time per 100 ms period, i.e. half a core. When the cgroup has used its quota, all its threads wait for the next period: **throttling**. |
| `limits.memory` | `memory.max` | **Hard cap.** If the cgroup can't reclaim enough (page cache, etc.) to stay under it, the kernel's OOM killer kills a process in the cgroup. |
| `requests.memory` | nothing, by default | Used by the scheduler and for eviction ranking, but not written to the cgroup unless the alpha MemoryQoS feature is on (`memory.min`). |
| no `limits.cpu` | `cpu.max` = `max` | No cap: the container can use any idle CPU. |

Two consequences people learn the hard way:

- **CPU is compressible, memory is not.** Over the CPU limit you get *slower*; over the memory
  limit you get *killed*. Nothing is killed for CPU.
- **A CPU limit throttles even on an idle node.** A multi-threaded program can burn its whole
  quota in the first few milliseconds of every period and then sit frozen for the rest. Its
  latency suffers while `kubectl top node` shows the machine mostly idle. Many platform teams
  set CPU requests on everything and CPU limits only where a hard cap is needed.

The exact numbers in `cpu.weight` depend on the runtime's conversion from millicores (it has
changed between versions), so don't memorize them: read the file. Bigger request, bigger
weight.

### How a memory kill shows up

When a container hits `memory.max`, the kernel kills the biggest process in the cgroup with
SIGKILL. If that is the container's main process, the container exits with code **137**
(128 + 9) and the kubelet records:

```
lastState:
  terminated:
    exitCode: 137
    reason: OOMKilled
```

The app's own logs show nothing: it had no chance to log. `kubectl describe pod` shows
`Last State: Terminated, Reason: OOMKilled`, and the restart count climbs into
`CrashLoopBackOff`. If a *child* process was killed instead (a worker, a shell's
subcommand), the main process may survive and the only clue is `memory.events` in the
cgroup (`oom_kill 1`) or the node's kernel log.

### How CPU throttling shows up

Throttling never appears in Pod status. You find it in the cgroup's `cpu.stat`:

```
nr_periods 223          # periods in which the cgroup wanted CPU
nr_throttled 67         # periods in which it hit the quota and had to wait
throttled_usec 2994906  # total time spent waiting
```

A high `nr_throttled / nr_periods` ratio means the limit is shaping the app's speed. In
Prometheus the same counters come from cAdvisor as
`container_cpu_cfs_throttled_periods_total` and `container_cpu_cfs_periods_total`. The
symptoms are indirect: slow responses, start-ups that take ten times longer than on a
laptop, and probes that time out, which turns throttling into restarts.

### QoS classes

The kubelet puts every Pod in a **quality of service** class, derived from its resources
(you can't set it directly) and shown in `status.qosClass`:

| Class | Rule | Meaning |
|---|---|---|
| **Guaranteed** | *Every* container (init containers too) has CPU and memory **limits**, and requests equal to them (requests default to limits if omitted). | Last to be evicted. Lowest OOM-kill priority (`oom_score_adj` -997). Eligible for exclusive CPUs with the static CPU manager. |
| **Burstable** | At least one container has a CPU or memory request or limit, but the Pod isn't Guaranteed. | Middle. Its OOM score depends on how much memory it requested relative to the node. |
| **BestEffort** | No requests or limits at all, on any container. | First to be evicted and first OOM-killed (`oom_score_adj` 1000). |

A single sidecar without limits drops the whole Pod from Guaranteed to Burstable. That's the
usual reason a "Guaranteed" service isn't.

### Node pressure and eviction

The kernel OOM killer acts per cgroup, instantly, when a *limit* is hit. **Eviction** is a
different mechanism, run by the **kubelet**, for when the *node itself* is running out:

1. The kubelet watches signals such as `memory.available`, `nodefs.available`,
   `imagefs.available` and `pid.available`, against thresholds (defaults include
   `memory.available<100Mi` and `nodefs.available<10%`).
2. Past a **soft** threshold for its grace period, or past a **hard** threshold
   immediately, it sets a node condition (`MemoryPressure`, `DiskPressure`, `PIDPressure`)
   and taints the node so no new Pods land there.
3. It first tries to reclaim node-level resources (delete unused images, dead containers).
   If that's not enough it evicts Pods, ranked by: whether the Pod uses **more than it
   requested**, then Pod **priority**, then how far over its request it is.
4. An evicted Pod is stopped and left in phase `Failed` with reason `Evicted` and a message
   saying which resource ran out. Its controller creates a replacement, maybe on the same
   node.

So requests matter at run time too: a Pod using less than it requested is close to the last
thing evicted, whatever its class. A BestEffort Pod requested nothing, so any use is "over".

### LimitRange and ResourceQuota

Two namespace-level objects shape what Pods may ask for. Both act at **admission** time, when
the Pod object is created, not on running Pods.

- A **LimitRange** sets per-container (or per-Pod) rules: `default` limits and
  `defaultRequest` requests filled into containers that don't set them, plus `min`, `max` and
  `maxLimitRequestRatio`. It is a mutating admission plugin: the Pod you get back has
  resources you never wrote. Delete a container's CPU limit and the LimitRange default comes
  straight back.
- A **ResourceQuota** caps the namespace total: `requests.cpu`, `limits.memory`, `pods`,
  object counts and more. Once a quota covers a resource, every new Pod must state it (or get
  it from a LimitRange), or it is refused with `must specify limits.memory`. A Pod that would
  push the total over is refused with `exceeded quota: ..., requested: ..., used: ...,
  limited: ...`.

Because quota is checked when each Pod is created, a **rolling update needs headroom**: with
`maxSurge: 1` the new ReplicaSet creates an extra Pod while the old ones still count. If the
namespace is right at its quota, the new ReplicaSet gets `FailedCreate` events and the
rollout hangs with the old Pods still serving (the [f07](../../00-fundamentals/f07-kubernetes-mental-model/)
pattern again).

### Right-sizing

A sensible starting method:

1. **Measure.** `kubectl top pod --containers` (metrics-server) for current usage; your
   metrics system for peaks over days. For memory, look at the *working set*
   (`container_memory_working_set_bytes`), which is what the kernel can't easily reclaim.
2. **Memory: request ≈ limit ≈ peak plus headroom.** Memory can't be taken back without a
   kill, so a big gap between request and limit is a bet that neighbours won't need theirs at
   the same time.
3. **CPU: request ≈ typical use under load**, so the scheduler packs honestly and you get
   your share under contention. Limit only if you need a hard cap, and then far enough above
   the request to cover start-up and bursts.
4. **Re-check after every major change**, or let the Vertical Pod Autoscaler's recommender
   suggest numbers without applying them (`updateMode: "Off"`).

## Try it

Use a scratch namespace on the `practice` cluster.

```bash
kubectl config use-context k3d-practice
kubectl create namespace l02-try
kubectl config set-context --current --namespace l02-try
```

**1. Watch resources become cgroup files.**

```bash
kubectl run sized --image=busybox:1.36.1 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"sized","image":"busybox:1.36.1","command":["sleep","3600"],
    "resources":{"requests":{"cpu":"250m","memory":"64Mi"},"limits":{"cpu":"500m","memory":"128Mi"}}}]}}'
kubectl wait --for=condition=Ready pod/sized
kubectl get pod sized -o jsonpath='{.status.qosClass}{"\n"}'          # Burstable
kubectl exec sized -- cat /sys/fs/cgroup/cpu.max /sys/fs/cgroup/memory.max /sys/fs/cgroup/cpu.weight
```

Expect `50000 100000` (half a core per 100 ms), `134217728` (128 × 1024 × 1024) and a small
weight. Inside a container, `/sys/fs/cgroup` is the container's own cgroup, so you can read
its limits without going to the node.

**2. Throttling.** Burn CPU in a 100m-limited container and read the counters:

```bash
kubectl run burner --image=busybox:1.36.1 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"burner","image":"busybox:1.36.1","command":["sh","-c","while true; do :; done"],
    "resources":{"limits":{"cpu":"100m","memory":"32Mi"}}}]}}'
sleep 20
kubectl exec burner -- grep -E 'nr_periods|nr_throttled' /sys/fs/cgroup/cpu.stat
kubectl top pod burner
```

`nr_throttled` is a large fraction of `nr_periods`: the loop hits its cap in most periods. `kubectl top`
reports about `100m` however hard the loop spins. The QoS class is Guaranteed, because only
limits were set and requests defaulted to them.

**3. An OOM kill.** Ask `awk` to build a ~100 MB string in a 64Mi container:

```bash
kubectl run hog --image=busybox:1.36.1 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"hog","image":"busybox:1.36.1","command":["awk","BEGIN { s = sprintf(\"%100000000s\", \"\"); print \"survived\" }"],
    "resources":{"limits":{"memory":"64Mi"}}}]}}'
sleep 10
kubectl get pod hog -o jsonpath='{.status.containerStatuses[0].state.terminated}{"\n"}'
kubectl logs hog
```

Expect `"exitCode":137,"reason":"OOMKilled"` and empty logs.

**4. A LimitRange fills in what you left out, and a quota counts it.** Remove the earlier
Pods first, since running Pods count against a new quota too:

```bash
kubectl delete pod sized burner hog
kubectl create quota small --hard=limits.memory=256Mi,limits.cpu=1
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: LimitRange
metadata: { name: defaults }
spec:
  limits:
    - type: Container
      default: { cpu: 100m, memory: 64Mi }
      defaultRequest: { cpu: 50m, memory: 32Mi }
EOF
kubectl create deployment filler --image=busybox:1.36.1 --replicas=3 -- sleep 3600
kubectl get pod -l app=filler -o jsonpath='{.items[0].spec.containers[0].resources}{"\n"}'
kubectl describe quota small
kubectl scale deployment filler --replicas=5
kubectl get rs -l app=filler
kubectl get events --field-selector reason=FailedCreate -o custom-columns=MSG:.message | tail -1
```

The Deployment never mentioned resources, but each Pod has the LimitRange defaults. Three
Pods use 192Mi of the 256Mi quota, so the fifth is refused (`exceeded quota`), and the
ReplicaSet shows 4 of 5.

**5. See the QoS tree on the node.**

```bash
docker exec k3d-practice-agent-0 ls /sys/fs/cgroup/kubepods /sys/fs/cgroup/kubepods/burstable
```

You'll see `besteffort/` and `burstable/`, plus a `pod<uid>` directory for each Guaranteed
Pod on that node, if any. (Use the node your Pods are on: `kubectl get pods -o wide`.)

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace l02-try
```

## Common mistakes

- **"We never set a memory limit."** A LimitRange did. Check the live Pod
  (`kubectl get pod -o yaml`), not the manifest.
- **Removing a CPU limit to stop throttling, in a namespace with a LimitRange default.** The
  default comes back, often smaller than what you removed.
- **Reading exit code 137 as "the app crashed".** It's SIGKILL: an OOM kill (check
  `reason`), a failed liveness probe after the grace period, or an eviction.
- **Raising limits and not requests.** The scheduler still packs by the old requests, so the
  node is overcommitted and eviction and OOM kills follow under load.
- **Sizing to the quota's final state.** The rollout needs room for `maxSurge` extra Pods.
  It hangs with `FailedCreate ... exceeded quota` on the new ReplicaSet.
- **Calling a Pod Guaranteed because the main container is.** Every container, init
  containers and sidecars included, needs CPU and memory limits equal to requests.
- **Using `M` for `Mi`.** `128M` is about 122Mi. Usually harmless, sometimes the difference
  between fitting and not.

## AWS ↔ GCP

The mechanism is identical. What differs is the node: allocatable on EKS comes from the AMI's
bootstrap reservations (a function of instance size and max Pods); on GKE from Google's
reservation table per machine type. Both run cgroup v2 on current node images. GKE Autopilot
bills by Pod requests and rewrites them to its allowed ratios and minimums, so requests there
are literally your bill. VPA ships as a GKE add-on; on EKS you install it yourself.

## Check yourself

1. A Pod requests `cpu: 2` and the node is 90% idle, but the Pod is Pending with
   `Insufficient cpu`. How?
2. Which of these is enforced by the kernel and which by the kubelet: an OOM kill, an
   eviction? What evidence does each leave in Pod status?
3. Container A: requests cpu 100m/memory 128Mi, limits cpu 100m/memory 128Mi. Container B in
   the same Pod: no resources. What is the Pod's QoS class? What if the namespace has a
   LimitRange with defaults for both CPU and memory?
4. A service's p99 latency doubles after someone sets `limits.cpu: 200m`, but `kubectl top`
   shows it using only 150m on average. Explain, and say which file proves it.
5. The namespace quota has `limits.memory: 1Gi`. Three replicas at 300Mi each are running.
   You change the image tag. What happens and why?
6. Under memory pressure, which goes first: a Burstable Pod using 80% of its request, or one
   using 150% of its request?

<details>
<summary>Answers</summary>

1. The scheduler compares requests with *unreserved allocatable*, not usage. The other Pods on
   the nodes have already requested most of the CPU, even if they aren't using it.
2. The OOM kill is the kernel (cgroup `memory.max`): `lastState.terminated.reason:
   OOMKilled`, exit 137, restart count up. Eviction is the kubelet under node pressure: the
   Pod is `Failed` with `reason: Evicted` and a message naming the resource, and a
   replacement Pod is created.
3. Burstable: B has no limits. With a LimitRange that fills defaults, B gets limits and
   requests, but they're only equal if the LimitRange's `default` and `defaultRequest` are
   equal. With different values it is still Burstable.
4. Average use hides bursts. Within each 100 ms period the service uses its 20 ms of quota
   early and then waits, so requests queue. `cpu.stat` in the container's cgroup
   (`nr_throttled`, `throttled_usec`) proves it.
5. The rollout creates a fourth Pod (maxSurge 1), which would make 1200Mi of limits against a
   1Gi quota. It's refused with `exceeded quota`; the new ReplicaSet shows `FailedCreate`
   events and the rollout hangs while the old Pods keep serving.
6. The one using 150% of its request: Pods over their requests are ranked for eviction
   before Pods under them (then by priority, then by how far over).

</details>

## Practice more

- [drills/b3-k8s-pending](../drills/b3-k8s-pending/): Pending on an idle cluster.
- [drills/b8-k8s-silent-restarts](../drills/b8-k8s-silent-restarts/): restarts with clean
  logs and "no memory limit".
- [drills/b7-k8s-rollout-stalled](../drills/b7-k8s-rollout-stalled/): a rollout that makes
  no new Pods at all.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 4 "Using cgroups for processes in our Pods".
- Kubernetes docs:
  [Resource management for Pods and containers](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/),
  [Pod quality of service classes](https://kubernetes.io/docs/concepts/workloads/pods/pod-qos/),
  [Node-pressure eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/),
  [Limit ranges](https://kubernetes.io/docs/concepts/policy/limit-range/),
  [Resource quotas](https://kubernetes.io/docs/concepts/policy/resource-quotas/),
  [Reserve compute resources for system daemons](https://kubernetes.io/docs/tasks/administer-cluster/reserve-compute-resources/),
  [About cgroup v2](https://kubernetes.io/docs/concepts/architecture/cgroups/).
- Linux kernel docs: [Control Group v2](https://docs.kernel.org/admin-guide/cgroup-v2.html)
  (`cpu.max`, `cpu.weight`, `memory.max`, `memory.events`).
