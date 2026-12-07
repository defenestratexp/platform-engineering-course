# l04 The control plane: API server, scheduler, controllers

By the end you can follow a request through the API server, name the controller loop behind
any automatic behaviour, explain how the scheduler picks a node (filter, score, bind), and
use node affinity, pod affinity and anti-affinity, taints and tolerations, topology spread
and priority to put Pods exactly where they should run. You can also read a
`FailedScheduling` message and say which rule rejected each node.

## Why it matters on a platform team

Placement rules are how a platform keeps replicas out of a single failure domain, keeps
noisy batch work off latency-sensitive nodes, reserves expensive hardware, and drains nodes
for upgrades without outages. They're also the most common reason a Pod sits `Pending` while
someone insists the cluster "has plenty of room". The scheduler always explains itself; you
need to know how to read it.

## Concepts

### The control plane, briefly

[f07](../../00-fundamentals/f07-kubernetes-mental-model/) walked a `kubectl apply` through
the API server. The short version, to build on:

- **kube-apiserver** is the only component that reads and writes the store (etcd, see
  [l05](../l05-etcd-watches/)). Each request is authenticated, authorized, passed through
  mutating admission, validated, passed through validating admission, and persisted. Every
  other component is a client of it.
- Everything else is a **controller**: a loop that watches some objects through the API
  server and writes other objects (or the world) to make them match.
- Resources live in **API groups** and versions: core objects under `/api/v1`, everything
  else under `/apis/<group>/<version>` (`apps/v1`, `batch/v1`, `policy/v1`).
  `kubectl api-resources` lists them, with short names and whether they're namespaced.
  CustomResourceDefinitions add new groups at run time, which is how operators extend the
  API.

### kube-controller-manager: many loops in one process

The **kube-controller-manager** is one binary running dozens of independent controllers,
each with its own watch and work queue. A few you meet weekly:

| Controller | Watches | Does |
|---|---|---|
| Deployment | Deployments, ReplicaSets | Creates and scales ReplicaSets for rollouts. |
| ReplicaSet | ReplicaSets, Pods | Creates or deletes Pods to match `replicas`. |
| DaemonSet | DaemonSets, Nodes, Pods | Creates one Pod per eligible node. (It sets node affinity on each Pod and lets the scheduler bind it.) |
| Job / CronJob | Jobs, CronJobs, Pods | Runs Pods to completion, creates Jobs on schedule. |
| EndpointSlice | Services, Pods | Keeps each Service's list of ready Pod IPs. |
| Node lifecycle | Nodes, Leases | Marks silent nodes `NotReady`/`Unknown`, taints them, triggers eviction. |
| Namespace | Namespaces | Deletes everything inside a namespace being deleted. |
| Garbage collector | ownerReferences | Deletes children whose owner is gone. |
| ServiceAccount / token | Namespaces, ServiceAccounts | Creates the `default` ServiceAccount in every namespace. |

On a cloud, the **cloud-controller-manager** runs the loops that need the cloud's API:
creating load balancers for `type: LoadBalancer` Services, labelling nodes with their zone
and instance type, and deleting Node objects whose VM is gone. That's why a LoadBalancer
Service stays `<pending>` on a bare cluster: nobody runs that loop (k3s ships a small one
that uses host ports instead).

When one of these behaviours doesn't happen, ask which controller should have done it, and
look at the events on the object it watches.

### The scheduler

**kube-scheduler** watches for Pods with no `spec.nodeName` and, one Pod at a time, picks a
node. It's built as a pipeline of **plugins** at fixed extension points (the *scheduling
framework*). The ones that matter for debugging:

1. **PreFilter / Filter: can the Pod run on this node at all?** Each filter plugin removes
   nodes. Among the defaults:
   - `NodeUnschedulable` (cordoned nodes), `NodeName`, `NodePorts` (host port clashes)
   - `NodeResourcesFit`: do the Pod's **requests** fit in allocatable minus other Pods'
     requests ([l02](../l02-resources-qos/))
   - `NodeAffinity`: `nodeSelector` and required node affinity
   - `TaintToleration`: `NoSchedule`/`NoExecute` taints the Pod doesn't tolerate
   - `InterPodAffinity`: required pod affinity and anti-affinity
   - `PodTopologySpread`: spread constraints with `DoNotSchedule`
   - `VolumeBinding`, `VolumeZone`, `NodeVolumeLimits`: can its volumes be used there
2. **PostFilter: nothing fits.** The default plugin tries **preemption** (below). If that
   fails too, the Pod stays `Pending` with a `FailedScheduling` event that counts, per
   reason, how many nodes each filter rejected.
3. **PreScore / Score: which of the survivors is best?** Scoring plugins rank nodes:
   preferred node and pod affinity, spread with `ScheduleAnyway`, `PreferNoSchedule`
   taints, how full each node is, whether it already has the image. The weighted total wins.
4. **Reserve, Permit, PreBind, Bind.** The scheduler assumes the Pod is on the node in its
   cache, provisions late-bound volumes if needed, and finally writes a **Binding** through
   the API server, which sets `spec.nodeName`. The kubelet takes it from there
   ([l03](../l03-kubelet-lifecycle/)).

A Pod that can't be placed goes to an "unschedulable" queue and is retried when something
changes that might help (a node added, a Pod deleted, a label changed).

Reading the event:

```
0/2 nodes are available: 1 node(s) didn't match pod topology spread constraints,
1 node(s) had untolerated taint(s). preemption: 0/2 nodes are available:
1 No preemption victims found for incoming pod, 1 Preemption is not helpful for scheduling.
```

Each clause is one filter plugin and how many nodes it rejected. They add up to the node
count. Fix the rule that rejected the node you *wanted*, not every clause.

### Node affinity and nodeSelector

`nodeSelector` is the simple form: every listed label must match exactly.
**Node affinity** is the expressive form:

```yaml
affinity:
  nodeAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:     # a filter: must match
      nodeSelectorTerms:
        - matchExpressions:
            - { key: topology.kubernetes.io/zone, operator: In, values: [zone-a, zone-b] }
    preferredDuringSchedulingIgnoredDuringExecution:    # a score: nice to have
      - weight: 50
        preference:
          matchExpressions:
            - { key: node.kubernetes.io/instance-type, operator: In, values: [m6i.large] }
```

Operators: `In`, `NotIn`, `Exists`, `DoesNotExist`, `Gt`, `Lt`. Multiple
`nodeSelectorTerms` are ORed; expressions inside one term are ANDed. "IgnoredDuringExecution"
means a running Pod isn't moved if the node's labels later change.

Well-known node labels to build rules on: `kubernetes.io/hostname`,
`topology.kubernetes.io/zone`, `topology.kubernetes.io/region`,
`node.kubernetes.io/instance-type`, `kubernetes.io/arch`.

### Pod affinity and anti-affinity

These place a Pod relative to **other Pods**, within a **topology domain** named by a node
label (`topologyKey`):

```yaml
affinity:
  podAntiAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:
      - topologyKey: kubernetes.io/hostname           # domain = one node
        labelSelector: { matchLabels: { app: api } }  # "other api Pods"
```

"Never put two `api` Pods on the same node." With `required` it's a hard filter: with three
replicas and two eligible nodes, the third Pod is `Pending` forever. With `preferred` (a
weighted score) the scheduler spreads when it can and doubles up when it must. Pod
**affinity** is the opposite ("put me near Pods labelled `app: cache`"). Both are expensive
to evaluate in large clusters, which is one reason topology spread exists.

### Taints and tolerations

Affinity is the Pod choosing nodes. A **taint** is a node repelling Pods:

```bash
kubectl taint node worker-3 dedicated=gpu:NoSchedule
```

A taint is `key=value:effect`. A Pod may land on the node only if it has a matching
**toleration**:

```yaml
tolerations:
  - { key: dedicated, operator: Equal, value: gpu, effect: NoSchedule }
  # or: { key: dedicated, operator: Exists }  - any value, any effect
```

Effects: `NoSchedule` (filter: new Pods without the toleration are kept off),
`PreferNoSchedule` (score: avoid if possible), `NoExecute` (also **evicts** running Pods
that don't tolerate it, optionally after `tolerationSeconds`).

A toleration **allows**, it doesn't **attract**: a tolerating Pod can still land anywhere.
Dedicating nodes takes both a taint (keep others off) and node affinity (keep these on).

The control plane uses taints itself: `node.kubernetes.io/not-ready`, `unreachable`,
`memory-pressure`, `disk-pressure`, `unschedulable` (cordon). Every Pod gets default
tolerations for `not-ready` and `unreachable` with `tolerationSeconds: 300`, which is the
five-minute wait before Pods leave a dead node. **DaemonSet Pods** automatically tolerate the
node-condition taints, but **not your custom taints**: a DaemonSet that must run everywhere
needs explicit tolerations for them, and when it lacks one the DaemonSet controller simply
doesn't create a Pod for that node. `kubectl get ds` then shows a smaller DESIRED count and
looks perfectly healthy.

### Topology spread constraints

The modern way to say "spread these Pods evenly over zones (or nodes)":

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: topology.kubernetes.io/zone
    whenUnsatisfiable: DoNotSchedule        # filter; ScheduleAnyway = score only
    labelSelector: { matchLabels: { app: web } }
```

**Skew** is the difference between the domain with the most matching Pods and the domain with
the fewest. A node is filtered out if placing the Pod there would make the skew exceed
`maxSkew`. Two fields decide **which domains count**, and they are the source of most
surprises:

- `nodeAffinityPolicy` (default `Honor`): nodes the Pod's node affinity excludes don't count
  as domains.
- `nodeTaintsPolicy` (default **`Ignore`**): nodes whose taints the Pod doesn't tolerate
  **still count**. So a zone whose only node is tainted is a domain the Pod can never enter,
  with zero Pods in it, which pins the minimum at zero. With `maxSkew: 1` you get exactly one
  Pod in every other zone and the rest `Pending`. Set `nodeTaintsPolicy: Honor` to leave
  such nodes out of the count.

`minDomains` forces a minimum number of domains to exist, and `matchLabelKeys` (for example
`pod-template-hash`) makes the spread apply per rollout revision rather than across old and
new Pods together.

### Priority and preemption

A **PriorityClass** gives Pods a number:

```yaml
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata: { name: tier-1 }
value: 100000
preemptionPolicy: PreemptLowerPriority     # or Never
description: "customer-facing services"
```

Pods reference it with `priorityClassName`. Higher-priority Pods are taken from the scheduling
queue first. If one can't be placed, the PostFilter step looks for a node where **evicting
lower-priority Pods** would make it fit, nominates that node (`status.nominatedNodeName`),
and deletes the victims gracefully. Victims are chosen to minimize disruption and the
scheduler tries to respect PodDisruptionBudgets, but doesn't guarantee to. Two built-in
classes, `system-cluster-critical` and `system-node-critical`, protect cluster add-ons.
Priority also ranks Pods for node-pressure eviction ([l02](../l02-resources-qos/)).

## Try it

The k3d `practice` cluster has two nodes, so you can see real placement decisions. Label
changes and taints affect the whole cluster: the clean-up step removes them.

```bash
kubectl config use-context k3d-practice
kubectl create namespace l04-try
kubectl config set-context --current --namespace l04-try
kubectl get nodes -L kubernetes.io/hostname
SERVER=k3d-practice-server-0; AGENT=k3d-practice-agent-0
```

**1. Read the controllers and the scheduler at work.**

```bash
kubectl create deployment spread --image=nginx:1.27-alpine --replicas=4
kubectl get events --sort-by=.lastTimestamp -o custom-columns=FROM:.reportingComponent,REASON:.reason,OBJECT:.involvedObject.name | tail -12
kubectl get pods -o wide
```

`deployment-controller` scaled a ReplicaSet, `replicaset-controller` created Pods,
`default-scheduler` bound each one, `kubelet` started them. Note how the four Pods are
spread: the scheduler's default scoring prefers spreading Pods of one ReplicaSet.

**2. A required anti-affinity that can't be met.**

```bash
kubectl patch deployment spread --type=json -p '[{"op":"add","path":"/spec/template/spec/affinity","value":
  {"podAntiAffinity":{"requiredDuringSchedulingIgnoredDuringExecution":[
    {"topologyKey":"kubernetes.io/hostname","labelSelector":{"matchLabels":{"app":"spread"}}}]}}}]'
sleep 10
kubectl get pods -o wide
kubectl describe "$(kubectl get pods --field-selector=status.phase=Pending -o name | head -1)" | grep -A2 FailedScheduling
```

Two nodes, four replicas, one per node allowed. The rollout stalls with the new Pods
`Pending`: `didn't match pod anti-affinity rules`. Undo it:

```bash
kubectl rollout undo deployment spread
```

**3. Taints, and why a DaemonSet may quietly skip a node.**

```bash
kubectl taint node "$SERVER" l04-try=yes:NoSchedule
kubectl create deployment after-taint --image=nginx:1.27-alpine --replicas=3
kubectl apply -f - <<'EOF'
apiVersion: apps/v1
kind: DaemonSet
metadata: { name: everywhere }
spec:
  selector: { matchLabels: { app: everywhere } }
  template:
    metadata: { labels: { app: everywhere } }
    spec:
      containers: [{ name: c, image: busybox:1.36.1, command: ["sleep", "3600"] }]
EOF
sleep 10
kubectl get pods -o wide -l 'app in (after-taint,everywhere)'
kubectl get ds everywhere           # DESIRED 1, not 2
```

All `after-taint` Pods are on the agent, and the DaemonSet wants only one Pod. Add a
toleration and watch DESIRED become 2:

```bash
kubectl patch ds everywhere --type=json -p '[{"op":"add","path":"/spec/template/spec/tolerations","value":[{"key":"l04-try","operator":"Exists"}]}]'
kubectl rollout status ds everywhere
kubectl get ds everywhere
```

**4. Spread and the tainted domain.** Label each node as its own "zone", then spread over it:

```bash
kubectl label node "$SERVER" l04-try/zone=a
kubectl label node "$AGENT"  l04-try/zone=b
kubectl apply -f - <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: { name: zonal }
spec:
  replicas: 3
  selector: { matchLabels: { app: zonal } }
  template:
    metadata: { labels: { app: zonal } }
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: l04-try/zone
          whenUnsatisfiable: DoNotSchedule
          labelSelector: { matchLabels: { app: zonal } }
      containers: [{ name: c, image: busybox:1.36.1, command: ["sleep", "3600"] }]
EOF
sleep 10
kubectl get pods -l app=zonal -o wide        # 1 Running on the agent, 2 Pending
kubectl describe "$(kubectl get pods -l app=zonal --field-selector=status.phase=Pending -o name | head -1)" | grep -A3 FailedScheduling
```

Zone `a` is tainted, so no `zonal` Pod can go there, yet it still counts as a domain with zero
Pods. Before you look up the field that changes this, predict what happens if you remove the
taint instead.

**Clean up** (this one matters: the labels and taint are on shared nodes):

```bash
kubectl taint node "$SERVER" l04-try-
kubectl label node "$SERVER" "$AGENT" l04-try/zone-
kubectl config set-context --current --namespace default
kubectl delete namespace l04-try
kubectl get nodes --show-labels | grep -c l04-try        # 0
kubectl describe nodes | grep Taints                     # <none> on both
```

## Common mistakes

- **Required anti-affinity with more replicas than domains.** The extras are `Pending`
  forever, and a rollout with `maxSurge` needs one more domain than you think.
- **A toleration expected to attract.** It only permits. Add node affinity too if the Pods
  must go to those nodes.
- **A DaemonSet "healthy" at 4/4 on a 5-node cluster.** One node has a taint it doesn't
  tolerate. Compare DESIRED with the node count.
- **Spread constraints over a tainted or empty domain.** With `nodeTaintsPolicy: Ignore` (the
  default) the tainted domain still counts and blocks placement elsewhere.
- **Label typos in selectors and affinity.** Nothing validates that a label value exists on
  any node. The scheduler says `didn't match Pod's node affinity/selector`.
- **Setting `spec.nodeName` by hand.** It skips the scheduler entirely: no filters, no
  resource check. The kubelet may then reject the Pod (`OutOfcpu`, `OutOfmemory`).
- **Cordoning instead of draining.** `kubectl cordon` only stops new Pods; existing ones stay
  until you `drain` (which respects PodDisruptionBudgets).

## AWS ↔ GCP

| Concept | EKS | GKE |
|---|---|---|
| Zone label | `topology.kubernetes.io/zone` (e.g. `us-east-1a`) | same (e.g. `us-central1-a`) |
| Node group label | `eks.amazonaws.com/nodegroup` | `cloud.google.com/gke-nodepool` |
| Dedicated hardware | taint the managed node group (taints in its config) + affinity on the label | node pool taints + affinity on the node pool label; GPU pools are tainted automatically |
| Spot/preemptible | `eks.amazonaws.com/capacityType: SPOT` | `cloud.google.com/gke-spot: "true"` |
| Autoscaling and Pending | Cluster Autoscaler or Karpenter react to unschedulable Pods | cluster autoscaler / node auto-provisioning react to unschedulable Pods |

Autoscalers only add nodes that would make a Pending Pod schedulable, by simulating the same
filters. A Pod whose affinity names a label no node group produces never triggers a scale-up.

## Check yourself

1. Which component sets `spec.nodeName`, and through what object?
2. Event: `0/3 nodes are available: 1 node(s) had untolerated taint(s), 2
   Insufficient memory.` Which plugin produced each clause, and what are your options?
3. Your DaemonSet shows DESIRED 5 on a 6-node cluster. Name two causes.
4. Three zones, a Deployment with zone spread `maxSkew: 1, DoNotSchedule`. Zone c's only node
   is tainted for maintenance and the Pods don't tolerate it. How many of 6 replicas run,
   and what single field changes that?
5. What's the difference between a taint with `NoSchedule` and one with `NoExecute` for a Pod
   already running on the node?
6. A high-priority Pod is Pending and the event mentions preemption. What will happen to
   lower-priority Pods, and where do you see the node the scheduler chose?

<details>
<summary>Answers</summary>

1. The scheduler, by creating a Binding (the `pods/binding` subresource) through the API
   server. DaemonSet Pods are bound by the default scheduler too.
2. `TaintToleration` rejected one node, `NodeResourcesFit` two. Options: tolerate the taint
   (only if the Pod belongs there), lower the memory request if it's oversized, free up
   requests on the other nodes, or add capacity.
3. A node has a taint the DaemonSet doesn't tolerate; the DaemonSet's node affinity or
   nodeSelector excludes it; or the node is cordoned/not ready (`unschedulable` is tolerated
   by DaemonSets, so check taints first).
4. Zone c counts as a domain with 0 Pods, so a and b can each hold only 1: 2 run, 4 Pending.
   `nodeTaintsPolicy: Honor` drops zone c from the count, and all 6 run across a and b.
5. `NoSchedule` affects only new placements; the running Pod stays. `NoExecute` evicts the
   running Pod unless it tolerates the taint (and only after `tolerationSeconds` if set).
6. The scheduler deletes enough lower-priority Pods on one node (gracefully) to make room,
   sets `status.nominatedNodeName` on the pending Pod, and binds it there once space frees.

</details>

## Practice more

- [drills/b3-k8s-pending](../drills/b3-k8s-pending/): Pending on an idle cluster.
- [drills/b9-k8s-statefulset-pending](../drills/b9-k8s-statefulset-pending/): a StatefulSet
  Pod that never schedules.
- [drills/b7-k8s-rollout-stalled](../drills/b7-k8s-rollout-stalled/): a rollout with no new
  Pods, and where the controller recorded why.
- [drills/b1-k8s-no-endpoints](../drills/b1-k8s-no-endpoints/) and
  [drills/b12-k8s-canary-split](../drills/b12-k8s-canary-split/): the EndpointSlice
  controller and selectors.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 11 "The core of the control plane".
- Kubernetes docs:
  [Cluster architecture: components](https://kubernetes.io/docs/concepts/overview/components/),
  [Controllers](https://kubernetes.io/docs/concepts/architecture/controller/),
  [Scheduling framework](https://kubernetes.io/docs/concepts/scheduling-eviction/scheduling-framework/),
  [Assigning Pods to nodes](https://kubernetes.io/docs/concepts/scheduling-eviction/assign-pod-node/),
  [Taints and tolerations](https://kubernetes.io/docs/concepts/scheduling-eviction/taint-and-toleration/),
  [Pod topology spread constraints](https://kubernetes.io/docs/concepts/scheduling-eviction/topology-spread-constraints/),
  [Pod priority and preemption](https://kubernetes.io/docs/concepts/scheduling-eviction/pod-priority-preemption/),
  [Well-known labels, annotations and taints](https://kubernetes.io/docs/reference/labels-annotations-taints/),
  [Cloud controller manager](https://kubernetes.io/docs/concepts/architecture/cloud-controller/).
