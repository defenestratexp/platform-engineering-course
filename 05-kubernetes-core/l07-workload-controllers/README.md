# l07 Workload controllers

By the end you can pick the right controller for a workload, and set the fields that decide
how it rolls out, retries, runs on a schedule and survives a node drain, predicting what each
one does before you apply it.

## Why it matters on a platform team

Most production incidents in Kubernetes that aren't networking are rollout and lifecycle
behaviour: a deploy that briefly halves capacity, a batch job that retries a poison input all
weekend, a CronJob that starts a second copy on top of a slow first one, or a node upgrade
that stalls because a PodDisruptionBudget allows zero evictions. These are all settings on the
controllers you'll review in every team's manifests and chart defaults.

## Concepts

Every workload controller does the same thing: watch its own objects and the pods it owns,
compare, create or delete pods to close the gap (see [f07](../../00-fundamentals/f07-kubernetes-mental-model/)).
They differ in what they promise about pods: how many, which ones, in what order, and when
they are allowed to stop.

| Controller | Promise | Typical use |
|---|---|---|
| Deployment | N interchangeable pods, replaced gradually on change | stateless services |
| StatefulSet | N pods with stable names, storage and order | databases, queues, anything with identity |
| DaemonSet | one pod per matching node | node agents: logs, metrics, CNI, CSI |
| Job | run pods until a number of them succeed | migrations, batch, one-off tasks |
| CronJob | create a Job on a schedule | periodic batch |

### Deployments and rolling updates

A Deployment manages ReplicaSets, one per version of the pod template. A change to
`spec.template` starts a **rollout**: the controller scales a new ReplicaSet up and the old
one down in steps. Two fields bound the steps, relative to `spec.replicas`:

- **`maxSurge`**: how many pods *above* the desired count may exist during the rollout.
- **`maxUnavailable`**: how many pods *below* the desired count may be unavailable.

Both accept a number or a percentage (surge rounds up, unavailable rounds down) and both
default to 25%. They can't both be zero. With 4 replicas:

| maxSurge | maxUnavailable | Behaviour |
|---|---|---|
| 1 | 0 | always 4 available; one new pod at a time; needs room for a 5th pod |
| 0 | 1 | never more than 4 pods; capacity dips to 3 during the rollout |
| 25% (1) | 25% (1) | the default: between 3 and 5 pods |

"Available" means **Ready for at least `minReadySeconds`** (default 0). Without a readiness
probe, a container is Ready as soon as it starts, so the controller happily replaces working
pods with ones that aren't serving yet. A readiness probe plus a small `minReadySeconds` is
what makes `maxUnavailable: 0` mean something.

Other fields you'll meet:

- **`progressDeadlineSeconds`** (default 600): if the rollout makes no progress for this long,
  the Deployment's `Progressing` condition becomes `False` with reason
  `ProgressDeadlineExceeded`, and `kubectl rollout status` exits non-zero. The rollout is not
  rolled back automatically; the old pods keep serving.
- **`revisionHistoryLimit`** (default 10): how many old ReplicaSets to keep at zero replicas.
  They are what `kubectl rollout undo` goes back to.
- **`kubectl rollout undo deploy/web --to-revision=3`** copies an old ReplicaSet's template
  back into the Deployment, which starts a normal rollout.
- **`kubectl rollout pause` / `resume`**: while paused, template changes are recorded but not
  rolled out, so you can make several changes and release them as one.
- **`strategy.type: Recreate`**: delete every old pod, then start the new ones. A short outage,
  but never two versions at once (useful when two versions can't share a database schema or a
  RWO volume).

### StatefulSets

A StatefulSet's pods are named `<name>-0`, `<name>-1`, ..., get a stable DNS name through the
headless Service in `serviceName`, and each gets its own claim from `volumeClaimTemplates` (see
[l06](../l06-storage/)).

- **`podManagementPolicy: OrderedReady`** (default): create pods one at a time in order, each
  only after the previous is Ready; delete in reverse order. **`Parallel`** creates and deletes
  them all at once. Ordering only affects scaling; updates always go one pod at a time.
- **Rolling updates go from the highest ordinal down**, one pod at a time, each waiting for the
  previous to be Ready.
- **`updateStrategy.rollingUpdate.partition: N`**: only pods with ordinal >= N are updated.
  Set it to the replica count, lower it step by step, and you have a manual canary.
- **`updateStrategy.rollingUpdate.maxUnavailable`** lets more than one pod update at once.
- **`updateStrategy.type: OnDelete`**: the controller never replaces pods itself; a pod picks
  up the new template only when you delete it.

A StatefulSet does not keep a pod on the same node. Node stickiness, when there is any, comes
from the volume (a local or zonal disk), not the controller.

### DaemonSets

A DaemonSet runs one pod on every node that matches its `nodeSelector`, affinity and
tolerations. The DaemonSet controller sets node affinity on each pod and the scheduler binds
it. Updates:

- **`RollingUpdate`** (default): `maxUnavailable` nodes at a time (default 1), or with
  `maxSurge` the new pod starts on a node before the old one is removed (only possible when
  the pod doesn't claim an exclusive host port).
- **`OnDelete`**: replace pods only when you delete them, for agents that must be restarted
  under human control.

Control-plane and tainted nodes only get the pod if it tolerates the taint. Agents that must run
everywhere (log shippers, CNI) tolerate everything.

### Jobs

A Job creates pods until enough of them **succeed**. It is the controller for "run to
completion".

- **`completions`**: how many successful pods are needed (default 1).
- **`parallelism`**: how many may run at once (default 1).
- **`completionMode: Indexed`**: each pod gets an index from 0 to `completions - 1` in the
  environment variable `JOB_COMPLETION_INDEX` (and an annotation and a label). The Job is done
  when each index has succeeded once. That is how you shard work: index N processes shard N.
- **`backoffLimit`** (default 6): failed pods allowed for the whole Job before it is marked
  `Failed`. Retries wait 10 s, 20 s, 40 s and so on, capped at 6 minutes.
- **`backoffLimitPerIndex`** (Indexed Jobs only): each index gets its own retry budget. An
  index that runs out is marked failed, and the other indexes **keep running**. The Job ends
  `Failed` with the bad indexes listed in `status.failedIndexes`. Add `maxFailedIndexes` to
  give up early when too many indexes have failed.
- **`podFailurePolicy`**: rules that classify a failure before it counts against the backoff
  limit, by container exit code or pod condition. Actions:
  - `FailJob`: stop the whole Job now (for "this input can never work").
  - `FailIndex`: fail this index now, no more retries (with `backoffLimitPerIndex`).
  - `Ignore`: don't count it (for example, pods killed by a node drain, matched by the
    `DisruptionTarget` condition).
  - `Count`: the default behaviour.

  It requires `restartPolicy: Never` in the pod template, because with `OnFailure` the kubelet
  restarts containers in place and the Job controller never sees the failed pod.
- **`activeDeadlineSeconds`**: a wall-clock limit for the whole Job; when it passes, running
  pods are killed and the Job fails with `DeadlineExceeded`. It wins over `backoffLimit`.
- **`ttlSecondsAfterFinished`**: delete the Job (and its pods) this long after it finishes.
  Without it, finished Jobs and their pods pile up until someone deletes them.

`restartPolicy` must be `Never` or `OnFailure`. With `OnFailure`, a crashing container restarts
inside the same pod (its restarts still count toward `backoffLimit`), and pod failure policies
don't apply.

Exit code meanings are a contract between the program and the Job spec. A worker that exits 1
for everything forces the Job to treat "network blip" and "corrupt file" the same way; a
worker that uses a distinct code for "permanent" lets `podFailurePolicy` stop wasting retries.

### CronJobs

A CronJob creates a Job from `jobTemplate` on a `schedule` in cron syntax.

- **`timeZone`**: an IANA name such as `Europe/Berlin`. Without it, the schedule is in the
  kube-controller-manager's time zone, which on managed clusters is usually UTC. Daylight
  saving changes mean a 02:30 run can happen twice or not at all on those days.
- **`concurrencyPolicy`**: what to do when a run is due and the previous one is still going.
  `Allow` (default) starts another, `Forbid` skips the new one, `Replace` kills the running one
  and starts the new one.
- **`startingDeadlineSeconds`**: if the controller misses a start time (controller down,
  `Forbid` blocking) by more than this, skip that run. Without it, the most recent missed run
  starts whenever the controller gets to it, however late (and more than 100 missed start
  times adds a `TooManyMissedTimes` warning event).
- **`successfulJobsHistoryLimit`** (default 3) and **`failedJobsHistoryLimit`** (default 1):
  how many finished Jobs to keep.
- **`suspend: true`** stops new runs without deleting anything.

Run one by hand with `kubectl create job --from=cronjob/report report-manual-1`. A manual run is
an ordinary Job: `concurrencyPolicy` does not apply to it.

Write the job itself so that a second run at the same time is harmless (idempotent, or
protected by a lock) anyway. `concurrencyPolicy` only covers runs of the same CronJob.

### PodDisruptionBudgets

There are two kinds of pod disruption:

- **Involuntary**: a node crashes, the kernel OOM-kills, a zone fails. Nothing can prevent
  these.
- **Voluntary**: someone or something deletes a pod on purpose, mostly by **eviction**:
  `kubectl drain`, node upgrades, the cluster autoscaler removing a node.

A **PodDisruptionBudget (PDB)** limits voluntary disruption for the pods its selector matches.
Set one of:

- `minAvailable`: at least this many (or this percentage) must stay healthy, or
- `maxUnavailable`: at most this many may be unhealthy at once.

The disruption controller computes `status.disruptionsAllowed` from the number of healthy
matching pods. The **Eviction API** (`POST .../pods/<name>/eviction`) checks it: if allowed, the
pod is deleted and the allowance goes down by one; if not, the API answers `429 Too Many
Requests` and the caller (drain, the autoscaler) waits and retries. A plain `kubectl delete pod`
**doesn't** use eviction and ignores PDBs.

Common traps:

- **A PDB that allows nothing.** `minAvailable: 100%`, `maxUnavailable: 0`, or `minAvailable:
  1` on a single replica: `disruptionsAllowed` is 0 forever, and every node drain hangs. Cluster
  upgrades on managed platforms either wait, or give up and force the eviction after a timeout.
- **`minAvailable` equal to `replicas`**: same thing, just less obvious.
- **Selectors that match nothing**: the PDB protects nothing, and nobody notices.
- `unhealthyPodEvictionPolicy: AlwaysAllow` lets drains evict pods that are already unhealthy
  (crash-looping) even when the budget is exhausted, so a broken app can't block maintenance.

PDBs and rollouts are separate: a Deployment rollout doesn't go through eviction and doesn't
look at the PDB. `maxUnavailable` on the Deployment protects you during a rollout; the PDB
protects you during a drain.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l07-try
kubectl config set-context --current --namespace l07-try
```

**1. Watch a rollout respect maxSurge and maxUnavailable.**

```bash
kubectl create deployment web --image=nginxinc/nginx-unprivileged:1.27-alpine --replicas=4
kubectl patch deploy web -p '{"spec":{"strategy":{"rollingUpdate":{"maxSurge":1,"maxUnavailable":0}}}}'
kubectl rollout status deploy/web
kubectl get rs -w &      # watch the two ReplicaSets trade pods
kubectl set env deploy/web RELEASE=2
kubectl rollout status deploy/web; kill %1
kubectl rollout history deploy/web
kubectl rollout undo deploy/web
```

The new ReplicaSet goes up by one, the old goes down by one, never more than 5 pods in total.

**2. An Indexed Job with a retry budget per index.**

```bash
kubectl apply -f - <<'EOF'
apiVersion: batch/v1
kind: Job
metadata: { name: shards }
spec:
  completionMode: Indexed
  completions: 4
  parallelism: 2
  backoffLimitPerIndex: 1
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: w
          image: busybox:1.37
          command: [sh, -c, 'echo "shard $JOB_COMPLETION_INDEX"; [ "$JOB_COMPLETION_INDEX" != 2 ]']
EOF
kubectl get pods -l job-name=shards -w
```

Index 2 fails twice (one try plus one retry), the others succeed. Then:

```bash
kubectl get job shards -o jsonpath='{.status.completedIndexes} / {.status.failedIndexes}{"\n"}'
kubectl get job shards -o jsonpath='{.status.conditions[*].reason}{"\n"}'
```

`0-1,3 / 2`, and the reason `FailedIndexes`.

**3. Stop retrying a permanent failure.** Delete the Job, add this under `spec`, change the
container to `exit 42` for index 2, and apply again:

```yaml
  podFailurePolicy:
    rules:
      - action: FailJob
        onExitCodes: { operator: In, values: [42] }
```

The Job fails at the first exit 42 with reason `PodFailurePolicy`, without a retry.

**4. A CronJob, run by hand.**

```bash
kubectl create cronjob tick --image=busybox:1.37 --schedule='*/30 * * * *' -- sh -c 'date; echo tick'
kubectl create job --from=cronjob/tick tick-now
kubectl wait --for=condition=Complete job/tick-now --timeout=60s
kubectl logs job/tick-now
```

**5. A PDB and a dry-run eviction.**

```bash
kubectl create poddisruptionbudget web --selector=app=web --max-unavailable=1
kubectl get pdb web            # ALLOWED DISRUPTIONS: 1
POD=$(kubectl get pods -l app=web -o name | head -1 | cut -d/ -f2)
cat > /tmp/evict.json <<EOF
{"apiVersion":"policy/v1","kind":"Eviction","metadata":{"name":"$POD","namespace":"l07-try"}}
EOF
kubectl create --raw "/api/v1/namespaces/l07-try/pods/$POD/eviction?dryRun=All" -f /tmp/evict.json
```

The dry run is accepted and nothing is deleted. Now `kubectl patch pdb web --type merge -p
'{"spec":{"maxUnavailable":0}}'` and run the same `create --raw` again: `Cannot evict pod as it
would violate the pod's disruption budget`, the 429 a node drain would get.

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace l07-try
```

## Common mistakes

- **No readiness probe with `maxUnavailable: 0`.** New pods count as available the moment they
  start, so capacity drops anyway while they warm up.
- **`maxSurge` on a nearly full cluster.** The surge pod can't schedule, and the rollout waits
  until `progressDeadlineSeconds`.
- **`restartPolicy: OnFailure` with `podFailurePolicy`.** Refused by the API server: the pod
  failure policy needs `Never`.
- **`backoffLimit` when you meant `backoffLimitPerIndex`.** One bad shard uses up the Job's
  whole budget and stops the healthy shards too.
- **CronJob with no `concurrencyPolicy`.** The default is `Allow`: a slow run and the next one
  overlap.
- **No `ttlSecondsAfterFinished` and no history limits.** Thousands of completed Jobs and pods
  in etcd, slowing everything that lists them.
- **A PDB with zero allowed disruptions.** Node drains hang; the upgrade blames "the platform".
- **Expecting a PDB to slow a rollout, or `kubectl delete` to respect a PDB.** Neither uses
  the eviction path.

## Practice more

- [drills/b7-k8s-rollout-stalled](../drills/b7-k8s-rollout-stalled/): a rollout that hangs
  with no new pods.
- [drills/b13-k8s-write-deployment](../drills/b13-k8s-write-deployment/): a Deployment,
  Service and PDB written from a spec.
- [drills/b14-k8s-write-cronjob](../drills/b14-k8s-write-cronjob/): a CronJob and an Indexed
  Job with every limit spelled out.

## AWS ↔ GCP

The controllers are identical; the differences are in what drains your nodes:

| Event | EKS | GKE |
|---|---|---|
| Node upgrades | managed node groups drain with eviction; give up on a stuck PDB after a timeout and fail, unless you force | surge upgrades drain with eviction; respect PDBs for up to an hour, then evict anyway |
| Scale-down | Cluster Autoscaler or Karpenter, both use eviction and respect PDBs | cluster autoscaler, uses eviction and respects PDBs |
| Spot / preemptible nodes | Spot interruption: two-minute notice, handled by the node termination handler or Karpenter | Spot VMs: a short notice, graceful node shutdown; PDBs are not guaranteed |

## Check yourself

1. 4 replicas, `maxSurge: 0`, `maxUnavailable: 1`. What is the most pods that exist at once,
   and the fewest available?
2. A Job's pods exit 1 on network errors and 42 on corrupt input. Which fields make it retry
   the first and stop immediately on the second?
3. Why can't you combine `podFailurePolicy` with `restartPolicy: OnFailure`?
4. A CronJob runs every 5 minutes and sometimes takes 8. What happens with the default
   settings, and what would you set?
5. `kubectl drain` hangs on one pod for 20 minutes. What do you check first?
6. You want to canary a new image on one replica of a 5-replica StatefulSet. How?

<details>
<summary>Answers</summary>

1. At most 4 (no surge). At least 3 available.
2. `podFailurePolicy` with a `FailJob` rule (or `FailIndex` with `backoffLimitPerIndex`) on exit
   code 42, plus `backoffLimit` or `backoffLimitPerIndex` for the retries of other failures. Pod
   template `restartPolicy: Never`.
3. With `OnFailure` the kubelet restarts the container inside the same pod, so the pod never
   reaches `Failed` and the Job controller has no failed pod to apply the rules to. The API
   server rejects the combination.
4. `concurrencyPolicy: Allow` (default) starts the next run while the slow one is still going,
   so two overlap. Set `Forbid` (skip) or `Replace` (kill the old), and probably
   `startingDeadlineSeconds` and an `activeDeadlineSeconds` on the job.
5. A PodDisruptionBudget with zero allowed disruptions: `kubectl get pdb -A` and look at
   `ALLOWED DISRUPTIONS`, then the selector and the health of the pods it matches.
6. Set `updateStrategy.rollingUpdate.partition: 4`, change the image: only ordinal 4 updates.
   Lower the partition to roll further, or revert the image to roll back.

</details>

## The challenge

[challenge/README.md](challenge/README.md): write a sharded Job, a CronJob, a Deployment and a
PDB to a contract; the grader runs them and measures how they behave.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 15 "Installing applications" (applications as sets of
  controllers and objects) and ch. 8 (StatefulSets and storage).
- Deployments: <https://kubernetes.io/docs/concepts/workloads/controllers/deployment/>
- StatefulSets: <https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/>
- DaemonSets: <https://kubernetes.io/docs/concepts/workloads/controllers/daemonset/>
- Jobs, including Indexed Jobs, backoff limit per index and pod failure policy:
  <https://kubernetes.io/docs/concepts/workloads/controllers/job/>
- CronJobs: <https://kubernetes.io/docs/concepts/workloads/controllers/cron-jobs/>
- Disruptions and PodDisruptionBudgets:
  <https://kubernetes.io/docs/concepts/workloads/pods/disruptions/>
- API-initiated eviction: <https://kubernetes.io/docs/concepts/scheduling-eviction/api-eviction/>
