# 05 Kubernetes core

Architecture and the control plane, the API and etcd, scheduling, the kubelet and pod
lifecycle, workloads, configuration, storage. *(Love & Vyas; Kubernetes Cookbook; Levan)*

The lessons build on [f07 Kubernetes mental model](../00-fundamentals/f07-kubernetes-mental-model/):
they open up each box in that picture (the Pod, the kubelet, the scheduler and controllers,
etcd) and then the objects you build workloads from. Every challenge runs on the k3d
`practice` cluster in its own namespace (`m05-l01` ... `m05-l08`). The drills below are extra
practice, linked from the lessons they fit.

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Pods from first principles: shared namespaces, pause, init containers, native sidecars, debug containers](l01-pods-first-principles/) | build: a Pod whose init container, sidecar and app must start in a strict order | k3d `practice`, kubectl, jq |
| l02 | [Resources, cgroups, QoS and eviction](l02-resources-qos/) | break/fix: an OOM-killed API, a throttled indexer and a quota that blocks the naive fix | k3d `practice`, kubectl, jq |
| l03 | [The kubelet and the pod lifecycle](l03-kubelet-lifecycle/) | break/fix: a service that restarts on start-up and drops requests on every rollout | k3d `practice`, kubectl, jq |
| l04 | [The control plane: API server, scheduler, controllers](l04-control-plane/) | break/fix: Pods Pending after a node is tainted for maintenance (affinity, taints, spread) | k3d `practice` (2 nodes), kubectl, jq |
| l05 | [etcd, watches and resourceVersion](l05-etcd-watches/) | see the lesson | k3d `practice`, kubectl |
| l06 | [Storage: volumes, PVs, StorageClasses and CSI](l06-storage/) | see the lesson | k3d `practice`, kubectl |
| l07 | [Workload controllers in depth](l07-workload-controllers/) | see the lesson | k3d `practice`, kubectl |
| l08 | [Configuration and packaging: ConfigMaps, Secrets, Helm, Kustomize](l08-config-packaging/) | see the lesson | k3d `practice`, kubectl |

Order: l01-l04 follow a Pod from its shape, to its resources, to the kubelet running it, to
the control plane that placed it; do them in order. l05 goes under the API server and is
best after l04. l06-l08 can be done in any order after l03.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [b1](drills/b1-k8s-no-endpoints/) `b1-k8s-no-endpoints` | Kubernetes: Service returns no route to host | ~30m | k3d `practice` cluster, kubectl |
| [b2](drills/b2-k8s-crashloop/) `b2-k8s-crashloop` | Kubernetes: CrashLoopBackOff after a config change | ~30m | k3d `practice` cluster, kubectl |
| [b3](drills/b3-k8s-pending/) `b3-k8s-pending` | Kubernetes: pod stuck Pending, no events for minutes | ~25m | k3d `practice` cluster, kubectl |
| [b4](drills/b4-k8s-probe-timeout/) `b4-k8s-probe-timeout` | Kubernetes: pod flaps Ready then NotReady under load | ~35m | k3d `practice` cluster, kubectl |
| [b7](drills/b7-k8s-rollout-stalled/) `b7-k8s-rollout-stalled` | Kubernetes: the rollout hangs and no new pods appear | ~25m | k3d `practice` cluster, kubectl |
| [b8](drills/b8-k8s-silent-restarts/) `b8-k8s-silent-restarts` | Kubernetes: the pod restarts and the logs say nothing | ~20m | k3d `practice` cluster, kubectl |
| [b9](drills/b9-k8s-statefulset-pending/) `b9-k8s-statefulset-pending` | Kubernetes: the StatefulSet pod never starts, and edit refuses | ~25m | k3d `practice` cluster, kubectl |
| [b12](drills/b12-k8s-canary-split/) `b12-k8s-canary-split` | Kubernetes: the canary that never sees a request | ~30m | k3d `practice` cluster, kubectl |
| [b13](drills/b13-k8s-write-deployment/) `b13-k8s-write-deployment` | Kubernetes: write the manifests for a new API, from the spec | ~25m | k3d `practice` cluster, kubectl, Python 3 |
| [b14](drills/b14-k8s-write-cronjob/) `b14-k8s-write-cronjob` | Kubernetes: the nightly backup ran twice and the reindex never stopped | ~20m | k3d `practice` cluster, kubectl, Python 3 |
