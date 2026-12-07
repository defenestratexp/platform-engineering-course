# 05 Kubernetes core

Architecture and the control plane, the API and etcd, scheduling, the kubelet and pod
lifecycle, workloads, configuration, storage. *(Love & Vyas; Kubernetes Cookbook; Levan)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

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
