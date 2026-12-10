# l04 Autoscaling and capacity

By the end you can explain how the HPA computes a replica count and tune its behaviour so
it scales fast and doesn't thrash, say what VPA and in-place resize do and when they fight
the HPA, predict how pod autoscaling and node autoscaling interact, design a priority
ladder with a scoped quota for batch work, protect a critical service through drains with
a PodDisruptionBudget, and choose an overcommit strategy per workload class.

This lesson builds on [05/l02](../../05-kubernetes-core/l02-resources-qos/) (requests,
limits, QoS, eviction, LimitRange, quota), [05/l04](../../05-kubernetes-core/l04-control-plane/)
(PriorityClass and preemption), [05/l07](../../05-kubernetes-core/l07-workload-controllers/)
(PodDisruptionBudgets) and [09/l01](../../09-managed-kubernetes-cloud/l01-gke-and-eks-architecture/)
(cluster autoscaler, NAP, ComputeClasses, Karpenter). It doesn't repeat them.

## Why it matters on a platform team

Capacity is where reliability and cost meet, and on a shared estate the platform team owns
the rules: which workloads get guaranteed resources, which get squeezed first, how fast
services scale out, and how many idle nodes the company pays for. The failures are
familiar: an HPA stuck on `<unknown>`, a service flapping between 2 and 10 replicas, a
node drain that hangs on a PDB, a batch job that evicts a payment service, a cluster that
never scales down because one pod blocks it.

## Concepts

### Three autoscalers, three questions

| Autoscaler | Question it answers | Acts on | Reads |
|---|---|---|---|
| **HorizontalPodAutoscaler** (HPA) | how many replicas? | a workload's `replicas` (through its `scale` subresource) | metrics APIs |
| **VerticalPodAutoscaler** (VPA) | how big should each pod be? | pod requests and limits | usage history |
| **Cluster autoscaler** (and NAP, Karpenter) | how many nodes? | node pools or instances | **Pending pods and requests**, never usage |

They are chained through **requests**. The HPA's utilization is usage divided by request.
The scheduler places by request. The cluster autoscaler adds a node when a pod's requests
don't fit anywhere and removes one when its pods' requests fit elsewhere. Wrong requests
break all three at once.

### How the HPA computes replicas

The HPA controller (in kube-controller-manager) runs every 15 seconds by default. For each
HPA:

1. It reads the metric for every pod of the target, from an aggregated metrics API:
   - `metrics.k8s.io`: CPU and memory, served by **metrics-server** (it scrapes each
     kubelet's resource metrics);
   - `custom.metrics.k8s.io`: per-pod or per-object metrics (requests per second, queue
     depth per worker), served by an adapter such as Prometheus Adapter, or KEDA, or the
     cloud's adapter;
   - `external.metrics.k8s.io`: metrics from outside the cluster (a cloud queue's
     backlog).
2. For a `Resource` metric with `type: Utilization`, it divides each pod's usage by the
   pod's **request** (the sum over its containers) and averages. No request on a container
   means no utilization: the HPA shows `<unknown>` and the `ScalingActive` condition says
   `FailedGetResourceMetric ... missing request for cpu`.
3. It computes `desired = ceil(currentReplicas × currentValue / targetValue)`. If the ratio
   is within a **tolerance** (10% by default) of 1.0, it does nothing.
4. With several metrics it computes a count for each and takes the **largest**.
5. Pods that are not yet Ready, or are missing metrics, are treated conservatively (as 0%
   when scaling out, 100% when scaling in), so a new pod's start-up spike doesn't trigger
   another scale-out and missing data doesn't cause a scale-in.
6. The `behavior` rules below limit how fast that number may change, then it writes
   `spec.replicas` on the target. The Deployment does the rest.

`minReplicas` and `maxReplicas` bound the result. If someone (or a GitOps tool) also sets
`replicas` on the Deployment, they fight the HPA: leave `replicas` out of the manifest
once an HPA owns it.

### Scaling behaviour: fast out, slow in

`spec.behavior` has a `scaleUp` and a `scaleDown` section, each with:

- `stabilizationWindowSeconds`: the HPA looks back over this window of recommendations and
  picks the **highest** (for scale-down) or **lowest** (for scale-up). A 300-second window
  on scale-down means "only scale in to a count that every recommendation in the last five
  minutes agreed was enough".
- `policies`: limits per period, e.g. `{type: Pods, value: 2, periodSeconds: 60}` (at most 2
  pods a minute) or `{type: Percent, value: 50, periodSeconds: 60}`.
- `selectPolicy`: `Max` (default: the policy allowing the biggest change), `Min`, or
  `Disabled` (never scale in this direction).

The defaults are reasonable: scale-up has no stabilization and may double (or add 4 pods)
every 15 seconds; scale-down has a 300-second stabilization window. Thrashing usually
comes from someone setting `scaleDown.stabilizationWindowSeconds: 0` to "save money": as
soon as replicas are added, per-pod usage falls, the next recommendation says fewer pods
are needed, the HPA scales in, usage per pod jumps, and round it goes.

```yaml
behavior:
  scaleUp:
    stabilizationWindowSeconds: 0
    policies:
      - { type: Percent, value: 100, periodSeconds: 30 }
  scaleDown:
    stabilizationWindowSeconds: 300
    policies:
      - { type: Pods, value: 1, periodSeconds: 60 }    # shed one pod a minute at most
```

Choosing the metric matters as much as tuning: CPU only works when CPU tracks load. For
I/O-bound services, scale on requests in flight or per second; for queue workers, on
backlog per worker. If you find yourself tuning around a start-up CPU spike, the metric is
wrong.

### Vertical scaling: VPA and in-place resize

The **VPA** (an add-on, not built in) has three parts: the **recommender** watches usage
and computes target requests; the **updater** evicts pods whose requests are far from the
target; the **admission controller** rewrites requests on new pods. Its `updateMode` is
`Off` (recommend only), `Initial` (set at pod creation, never evict), or `Recreate`/`Auto`
(evict to apply); newer releases add an in-place mode. In production, `Off` is the most
common: the recommendations become the numbers engineers put in manifests.

**In-place pod resize** is stable since Kubernetes 1.35: a pod's CPU and memory can change
through the pod's `resize` subresource without recreating it, subject to each container's
`resizePolicy` (some changes still need a container restart). It removes the biggest
objection to vertical autoscaling, eviction, but not the others.

**Don't let the HPA and the VPA act on the same metric for the same workload.** The HPA
scales out because CPU per pod is high; the VPA raises the CPU request, which lowers
utilization; the HPA scales in. Use the VPA in `Off` mode alongside an HPA, or scale
horizontally on a custom metric while the VPA sizes CPU and memory.

### Pods and nodes together

The cluster autoscaler only sees pods that are **Pending** because their requests don't
fit. Consequences:

- **The gap.** When the HPA adds replicas on a full cluster, they wait Pending until a node
  boots (a minute or several). Either keep HPA targets lower (permanent headroom, paid for
  all day), or **overprovision**: run placeholder pods at a negative priority that reserve
  room. A real pod preempts a placeholder at once; the placeholder goes Pending, which makes
  the autoscaler add a node in the background.
- **Scale-down blockers.** A node is removed only if all its pods can move. Pods that block
  it: a PDB that allows no disruption, pods not managed by a controller, pods with local
  storage (`emptyDir`) unless marked safe, pods annotated
  `cluster-autoscaler.kubernetes.io/safe-to-evict: "false"`, and on some versions
  `kube-system` pods without a PDB. One such pod keeps a node alive forever. On GKE,
  `kubectl describe` of the autoscaler status and the cluster autoscaler's visibility logs
  name the blocker.
- **Scale-in packs badly.** The scheduler never moves running pods; after a scale-out and
  scale-in, replicas can end up crowded on a few nodes. Topology spread constraints apply
  at scheduling time only; the descheduler can rebalance.
- **Profiles.** GKE's `optimize-utilization` profile removes nodes more aggressively than
  `balanced`; Karpenter's consolidation replaces nodes with cheaper ones. Both make
  correct PDBs and graceful shutdown more important, because pods move more often.

### PodDisruptionBudgets for drains, not just for safety

A PDB protects against **voluntary** disruption through the Eviction API: `kubectl drain`,
node upgrades, autoscaler scale-down, VPA evictions. It does nothing for node crashes. Two
ways to get it wrong:

- **Too strict**: `minAvailable: 100%`, `maxUnavailable: 0`, or `minAvailable` equal to
  the replica count. `disruptionsAllowed` is 0; every drain of a node with one of these
  pods hangs, and managed upgrades either stall or force-evict after a timeout.
- **Too loose, or absent**: a drain evicts every replica at once.

For services with an HPA, prefer `maxUnavailable: 1` (or a percentage): it stays correct as
the replica count changes. Test it: evict pods through the API and watch the second one
get `429 Too Many Requests` with `Cannot evict pod as it would violate the pod's
disruption budget`.

### A priority ladder

Priority decides scheduling order, who gets preempted, and node-pressure eviction order.
A platform usually defines a small, fixed ladder and stops tenants inventing their own:

| Class | Value (example) | Used for | `preemptionPolicy` |
|---|---|---|---|
| `system-node-critical`, `system-cluster-critical` | built in, ~2 billion | cluster add-ons (DNS, CNI) | preempt |
| `platform-critical` | 1,000,000 | ingress, policy webhooks, log agents | preempt |
| `tier-1` | 100,000 | customer-facing and money-moving services | preempt |
| (no class) | 0 | everything else | preempt |
| `batch` | -100 | reports, backfills, ML training | **Never** |
| `overprovisioning` | -1000 | placeholder pods | Never |

`preemptionPolicy: Never` means the pod waits in the queue rather than evicting anyone,
while still being ranked low for eviction itself. Two cautions: **never set
`globalDefault: true`** casually (it changes every new pod in the cluster that names no
class), and remember that priority alone is not protection: a tier-1 pod that uses more
memory than it requested can still be evicted under node pressure before a frugal
low-priority one, so tier 1 also gets **Guaranteed** QoS.

### Capping a class: quota scoped by priority

A ResourceQuota can apply to a **subset** of pods with `scopeSelector`. Scoping by priority
class caps a whole class of work, however it's packaged:

```yaml
apiVersion: v1
kind: ResourceQuota
metadata: { name: batch-budget }
spec:
  hard: { limits.cpu: "4", limits.memory: 8Gi, pods: "20" }
  scopeSelector:
    matchExpressions:
      - { scopeName: PriorityClass, operator: In, values: ["batch"] }
```

Only pods with `priorityClassName: batch` count against it, and once it covers
`limits.cpu`, every such pod must declare CPU limits (or get them from a LimitRange) or it
is refused. The same mechanism, in reverse, keeps tenants from using a high class: a quota
of zero pods scoped to `platform-critical` in tenant namespaces. Other scopes: `BestEffort`,
`NotBestEffort`, `Terminating`, `NotTerminating`, `CrossNamespacePodAffinity`.

### An overcommit strategy

**Overcommit** means the limits on a node add up to more than it has. Requests can never
be overcommitted (the scheduler won't allow it); limits can. Decide per workload class:

| Class | CPU | Memory | QoS | Why |
|---|---|---|---|---|
| Tier 1, latency-sensitive | request = expected peak; limit = request, or none | request = limit | Guaranteed | no surprises; last to be evicted |
| General services | request = typical; no limit, or a generous one | request ≈ limit | Burstable | use idle CPU; memory overcommit is what gets pods killed |
| Batch | small request; limit capped by a class quota | modest, with a limit | Burstable | fills idle capacity, gives way first |

A LimitRange `maxLimitRequestRatio` can cap how far limits may exceed requests in a
namespace. Track the ratio of requested to used CPU and memory per namespace: that's both
your waste and your chargeback figure.

## Try it

You'll need metrics-server (k3s ships it): `kubectl top nodes` should work.

```bash
kubectl config use-context k3d-practice
kubectl create namespace l04-try
kubectl config set-context --current --namespace l04-try
```

**1. A CPU-bound service and an HPA that can't compute.**

```bash
kubectl create configmap work --from-literal=work='#!/bin/sh
i=0; while [ $i -lt 20000 ]; do i=$((i+1)); done
printf "Content-Type: text/plain\r\n\r\nok\n"'
kubectl apply -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: { name: web }
spec:
  replicas: 1
  selector: { matchLabels: { app: web } }
  template:
    metadata: { labels: { app: web } }
    spec:
      containers:
        - name: web
          image: busybox:1.36.1
          command: ["httpd", "-f", "-p", "8080", "-h", "/www"]
          volumeMounts: [{ name: cgi, mountPath: /www/cgi-bin }]
      volumes: [{ name: cgi, configMap: { name: work, defaultMode: 0755 } }]
EOF
kubectl expose deployment web --port 80 --target-port 8080
kubectl apply -f - <<'EOF'
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata: { name: web }
spec:
  scaleTargetRef: { apiVersion: apps/v1, kind: Deployment, name: web }
  minReplicas: 1
  maxReplicas: 4
  metrics:
    - type: Resource
      resource: { name: cpu, target: { type: Utilization, averageUtilization: 50 } }
EOF
sleep 30; kubectl describe hpa web | sed -n '/Conditions/,$p'
```

Expect `<unknown>` and `missing request for cpu`.

**2. Give it a request and some load.**

```bash
kubectl set resources deployment web --requests=cpu=100m --limits=cpu=300m,memory=32Mi
kubectl run load --image=busybox:1.36.1 --restart=Never -- \
  sh -c 'while true; do wget -q -O /dev/null http://web/cgi-bin/work; done'
kubectl get hpa web -w      # Ctrl-C after it reaches 4
```

The TARGETS column climbs well past 50%, and replicas go up within a minute or two.

**3. Watch scale-down wait.** Stop the load and watch:

```bash
kubectl delete pod load
kubectl get hpa web -w
```

Replicas stay up for about five minutes (the default scale-down stabilization), then
fall. Set `scaleDown.stabilizationWindowSeconds: 0` with `kubectl edit hpa web` and repeat
steps 2 and 3 to see how quickly it drops.

**4. A PDB that blocks drains, and one that doesn't.**

```bash
kubectl create deployment keep --image=busybox:1.36.1 --replicas=2 -- sleep 3600
kubectl create poddisruptionbudget keep --selector=app=keep --min-available=100%
kubectl rollout status deployment keep
P=$(kubectl get pod -l app=keep -o jsonpath='{.items[0].metadata.name}')
kubectl create --raw /api/v1/namespaces/l04-try/pods/$P/eviction -f - <<EOF
{"apiVersion":"policy/v1","kind":"Eviction","metadata":{"name":"$P","namespace":"l04-try"}}
EOF
```

Expect `Cannot evict pod as it would violate the pod's disruption budget`. Replace the PDB
with `--max-unavailable=1` and the first eviction succeeds.

**5. A quota scoped to a priority class.**

```bash
kubectl create priorityclass l04-try-batch --value=-10 --preemption-policy=Never \
  --description="try-it batch class"
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: ResourceQuota
metadata: { name: batch-budget }
spec:
  hard: { limits.cpu: 500m, limits.memory: 256Mi }
  scopeSelector:
    matchExpressions:
      - { scopeName: PriorityClass, operator: In, values: ["l04-try-batch"] }
EOF
kubectl run b1 --image=busybox:1.36.1 --restart=Never --dry-run=server \
  --overrides='{"spec":{"priorityClassName":"l04-try-batch","containers":[{"name":"b1","image":"busybox:1.36.1","command":["sleep","60"],"resources":{"limits":{"cpu":"1","memory":"64Mi"}}}]}}'
kubectl run d1 --image=busybox:1.36.1 --restart=Never --dry-run=server \
  --overrides='{"spec":{"containers":[{"name":"d1","image":"busybox:1.36.1","command":["sleep","60"],"resources":{"limits":{"cpu":"1","memory":"64Mi"}}}]}}'
```

The batch pod is refused (`exceeded quota`); the same pod at default priority is not.

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace l04-try
kubectl delete priorityclass l04-try-batch
```

## Common mistakes

- **No CPU request on a container the HPA measures.** `<unknown>`, and no scaling.
- **`replicas:` in the manifest of an HPA-managed Deployment.** Every sync resets it.
- **Zero scale-down stabilization.** Thrashing, and every scale-in is a small outage if
  shutdown isn't graceful.
- **An HPA and a VPA both acting on CPU.** They undo each other.
- **`minAvailable: 100%` or `maxUnavailable: 0`.** Drains and upgrades hang.
- **A PDB selector that matches nothing.** Protects nothing, silently.
- **`globalDefault: true` on a new PriorityClass.** Changes the priority of every new pod.
- **Priority without QoS.** A high-priority Burstable pod over its memory request can still
  be evicted under pressure.
- **Expecting the cluster autoscaler to react to CPU usage.** It reacts to Pending pods.

## AWS ↔ GCP

| Need | GKE | EKS |
|---|---|---|
| Resource metrics | metrics-server, managed | metrics-server, installed as an add-on |
| Custom/external metrics for the HPA | Custom Metrics Stackdriver Adapter (Cloud Monitoring, including Managed Service for Prometheus) | Prometheus Adapter, KEDA, or the CloudWatch adapter |
| VPA | built-in add-on (enable per cluster); Autopilot sizes pods for you | install the upstream VPA |
| Node autoscaling | cluster autoscaler per node pool, NAP, ComputeClasses; profiles `balanced`/`optimize-utilization` | cluster autoscaler on node groups, or Karpenter (consolidation, disruption budgets) |
| Cost per team | GKE cost allocation (by namespace and label), billing export | split cost allocation data for EKS, Kubecost |

## Check yourself

1. An HPA targets 60% CPU. Three pods request 200m each and use 300m, 240m and 180m. What
   replica count does it want?
2. Why does an HPA with `scaleDown.stabilizationWindowSeconds: 0` tend to oscillate, even
   with a steady load?
3. Ten replicas scale out on a full cluster. What do the new pods do, which component
   reacts, and how would you shorten the wait?
4. A node won't scale down even though it's nearly idle. Name three things that could be
   holding it.
5. Why is a PDB with `minAvailable: 2` on a 2-replica Deployment a problem during an
   upgrade, and what would you use instead?
6. Batch jobs must never displace anything and must share 8 CPUs, however many jobs are
   submitted. What two objects implement that?

<details>
<summary>Answers</summary>

1. Utilizations are 150%, 120% and 90%, average 120%. `ceil(3 × 120 / 60)` = 6 replicas
   (subject to `maxReplicas` and the scale-up policies).
2. Adding pods lowers per-pod usage, so the very next recommendation asks for fewer pods;
   with no window, the HPA acts on it immediately, usage per pod rises again, and the cycle
   repeats. A window makes scale-in wait until recommendations have agreed for a while.
3. They're Pending (`Insufficient cpu`). The cluster autoscaler sees unschedulable pods
   and adds nodes, which takes a node boot. Keep headroom: lower HPA targets, or
   overprovisioning placeholder pods at negative priority that real pods preempt.
4. A PDB with no disruptions allowed, a pod not owned by a controller, a pod with local
   storage or `safe-to-evict: "false"`, (on some versions) kube-system pods without PDBs,
   or pods whose requests don't fit on any other node.
5. `disruptionsAllowed` is 0, so every eviction of those pods is refused and the node drain
   hangs. Use `maxUnavailable: 1` (and enough replicas that losing one is acceptable).
6. A PriorityClass with a negative value and `preemptionPolicy: Never`, and a ResourceQuota
   scoped to that PriorityClass capping `limits.cpu` (or `requests.cpu`) at 8.

</details>

## Practice more

- [05/drills/b3-k8s-pending](../../05-kubernetes-core/drills/b3-k8s-pending/): Pending on an
  idle cluster.
- [05/drills/b4-k8s-probe-timeout](../../05-kubernetes-core/drills/b4-k8s-probe-timeout/):
  a pod that flaps under load.

## The challenge

[challenge/README.md](challenge/README.md): an HPA that can't compute and then thrashes,
a tier-1 service that blocks drains and is evicted too early, and a batch fleet with no
limits at all. Fix the capacity rules; `verify.sh` drains, loads and watches.

## Further reading

- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 13 "Autoscaling" (HPA, VPA,
  custom metrics, cluster autoscaler, overprovisioning) and ch. 12 "Multitenancy"
  (requests, limits and noisy neighbours).
- Kubernetes docs:
  [Horizontal Pod Autoscaling](https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/),
  [HPA walkthrough](https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale-walkthrough/),
  [Resize CPU and memory resources assigned to containers](https://kubernetes.io/docs/tasks/configure-pod-container/resize-container-resources/),
  [Pod priority and preemption](https://kubernetes.io/docs/concepts/scheduling-eviction/pod-priority-preemption/),
  [Resource quotas: quota by priority class](https://kubernetes.io/docs/concepts/policy/resource-quotas/#resource-quota-per-priorityclass),
  [Specifying a disruption budget](https://kubernetes.io/docs/tasks/run-application/configure-pdb/),
  [API-initiated eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/api-eviction/).
- Cluster autoscaler FAQ (what blocks scale-down):
  <https://github.com/kubernetes/autoscaler/blob/master/cluster-autoscaler/FAQ.md> ·
  VPA: <https://github.com/kubernetes/autoscaler/tree/master/vertical-pod-autoscaler>
- GKE: [Cluster autoscaler](https://cloud.google.com/kubernetes-engine/docs/concepts/cluster-autoscaler),
  [Vertical Pod autoscaling](https://cloud.google.com/kubernetes-engine/docs/concepts/verticalpodautoscaler).
