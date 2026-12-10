# l05 Day-2 operations: audit, backup, restore and upgrades

By the end you can say what a platform team runs after the cluster is built, read and
write an API audit policy, explain the difference between an etcd snapshot and an
API-level backup and when each saves you, write a namespace backup and restore that
actually works (including volume data and the namespace baked into RBAC), plan an upgrade
around removed APIs, and recognise when a platform capability should become an operator.

## Why it matters on a platform team

Building a cluster takes a week; running it takes years. The work that fills those years
is unglamorous: answering "who deleted that?", restoring a namespace someone removed by
mistake, upgrading 30 clusters without breaking 400 services, proving to an auditor that
backups are tested. A platform with untested restores and no audit trail is one bad
afternoon from a very long week.

## Concepts

### What "day 2" covers

| Area | Question it answers | Where in this course |
|---|---|---|
| Audit and events | who did what, and what happened to this object? | this lesson |
| Platform observability | is the control plane healthy? are tenants? | this lesson (baseline), module 12 (in depth) |
| Backup and disaster recovery | what can we get back, how fast, from what? | this lesson |
| Upgrades | how do clusters, nodes and add-ons move forward safely? | this lesson (API removals), [09/l01](../../09-managed-kubernetes-cloud/l01-gke-and-eks-architecture/) (versions, surge and blue-green node upgrades, maintenance windows) |
| Platform services and abstractions | how do tenants get capabilities without tickets? | this lesson (overview), modules 13 and 15 |

### API audit logging

The API server can record every request it handles. What it records is set by an **audit
policy**: an ordered list of rules, **first match wins**, each with a level:

| Level | Records |
|---|---|
| `None` | nothing |
| `Metadata` | who (user, groups, impersonated user), what (verb, resource, namespace, name), when, from where, and the response code. No bodies |
| `Request` | metadata plus the request body |
| `RequestResponse` | metadata plus request and response bodies |

Each request passes through stages (`RequestReceived`, `ResponseStarted`,
`ResponseComplete`, `Panic`); `omitStages: ["RequestReceived"]` halves the volume without
losing anything useful.

```yaml
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages: ["RequestReceived"]
rules:
  - level: None                       # high-volume noise
    users: ["system:kube-proxy"]
    verbs: ["watch"]
  - level: Metadata                   # never log Secret or token contents
    resources:
      - group: ""
        resources: ["secrets", "configmaps", "serviceaccounts/token"]
  - level: RequestResponse            # every RBAC change in full
    resources:
      - group: "rbac.authorization.k8s.io"
  - level: Request                    # writes elsewhere: the body is the evidence
    verbs: ["create", "update", "patch", "delete", "deletecollection"]
  - level: Metadata                   # everything else
```

Order matters: the Secrets rule must come before the catch-all write rule, or Secret
bodies end up in the audit log. Events go to a log file on the control plane or to a
webhook backend; either way they leave the cluster for a store with retention and access
control of its own, because audit logs are themselves sensitive.

What audit answers that nothing else does: the user behind a deletion, the real identity
behind an impersonated request (`user` and `impersonatedUser` are both recorded), which
ServiceAccount read a Secret, and which requests a policy in `Audit` mode would have
blocked ([l02](../l02-admission-and-policy/): the failure is written as an annotation on
the audit event).

On managed clusters you don't write the policy: GKE writes Kubernetes audit events to Cloud
Audit Logs (Admin Activity logs for writes, always on; Data Access logs for reads, which
you enable), and EKS sends audit logs to CloudWatch Logs when control-plane logging is
enabled for the `audit` log type. In a FedRAMP-style environment, those logs (and their
retention) are part of the evidence for the audit and accountability controls.

### Events

**Events** are API objects (`kubectl get events`, the bottom of `kubectl describe`) written
by controllers and the kubelet: `FailedScheduling`, `BackOff`, `FailedCreate`,
`Evicted`. They are stored in etcd with a short time to live (one hour by default), so
yesterday's events are gone. If you want them for incident review, run an **event
exporter** that ships them to your log store or turns them into metrics.

### A platform observability baseline

Module 12 goes deep; the minimum a platform team runs on every cluster:

- **Logs**: container logs collected by a node agent (DaemonSet) and shipped off the
  cluster, plus audit logs. Per-tenant routing or access control if tenants must not read
  each other's logs.
- **Metrics**: control-plane health (API server request rate, errors and latency by verb;
  admission webhook latency; etcd), node health (node exporter), object state
  (kube-state-metrics: replicas, restarts, Pending pods, quota usage), and tenants' own
  application metrics.
- **Alerting** with runbook links, and a **dead man's switch**: an always-firing alert
  whose *absence* pages someone, because a broken alerting pipeline can't tell you it's
  broken.

### What can be lost, and what brings it back

| Loss | Example | What restores it |
|---|---|---|
| A few objects | a Deployment deleted by mistake | Git (if the object came from Git), or an API-level backup |
| A namespace | `kubectl delete namespace payments` | API-level backup **plus** volume data; Git covers only part |
| A cluster's control plane or etcd | corruption, a failed upgrade | etcd snapshot (self-managed), or the provider (managed), or rebuild and restore from API-level backups |
| A region | provider outage | another region with its own clusters and replicated data ([09/l04](../../09-managed-kubernetes-cloud/l04-multi-region-and-fleet/)) |

Two numbers frame every design: **RPO** (recovery point objective: how much data you can
lose, i.e. how old the last good backup may be) and **RTO** (recovery time objective: how
long the restore may take). A daily backup is a 24-hour RPO, whatever the slide says.

### etcd snapshots versus API-level backups

**etcd snapshots** (`etcdctl snapshot save`) capture the whole datastore at a point in time.

- Restores everything or nothing, to a cluster of the same Kubernetes version.
- Includes every Secret (encrypted only if encryption at rest was on), so the snapshot is
  as sensitive as the cluster.
- Only available where you run etcd yourself. On GKE and EKS the provider snapshots and
  repairs the control plane; you can't take or restore etcd snapshots.

**API-level backups** read objects through the API and write them somewhere else, along
with volume data. **Velero** is the common open-source tool; **Backup for GKE** is Google's
managed service.

- Select by namespace, label or kind; restore all or some, into the same or **another**
  namespace or cluster (`velero restore create --namespace-mappings payments:payments-dr`).
- Work on managed clusters, across versions (within API compatibility), and across clusters.
- Volume data comes either from **CSI volume snapshots** (fast, crash-consistent, same
  storage system) or from a **file-system copy** run on the node (slower, portable).
  Neither is application-consistent unless you add hooks: flush or freeze a database, or
  take a logical dump, before the snapshot.

**GitOps is not a backup**, but it shrinks what a backup must hold. Git restores the
objects you declared. It doesn't hold: volume data; Secret values (they live in the secret
store, [l03](../l03-secrets-management/)); objects created at run time by controllers or
humans; and anything someone changed by hand. The usual design is Git for desired state,
an API-level backup for the rest, and a secret store with its own backup and replication.

### What a restore actually has to do

Copying YAML from one namespace to another fails in instructive ways, and doing it once by
hand teaches you what tools like Velero handle for you:

- **Leave out what the cluster owns.** `status`, `metadata.uid`, `resourceVersion`,
  `creationTimestamp`, `managedFields`, `generation`. Applying an object with a stale
  `resourceVersion` fails with a conflict.
- **Leave out what the cluster makes for itself.** The `default` ServiceAccount, the
  `kube-root-ca.crt` ConfigMap, and ServiceAccount token Secrets are created in every
  namespace automatically, and a token Secret copied from elsewhere belongs to another
  namespace's identity.
- **Leave out controller-owned children.** Pods and ReplicaSets have `ownerReferences` to
  a Deployment. Restore the Deployment and let it create them; restore the children too
  and you get orphaned or duplicate pods.
- **Drop allocations.** A Service's `spec.clusterIP` is allocated by the cluster (applying
  one that's in use fails with `provided IP is already allocated`). A PVC's
  `spec.volumeName` binds it to a specific PersistentVolume, which a new namespace can't
  claim.
- **Rewrite the namespace where it's baked in.** `metadata.namespace` is the obvious one.
  RoleBinding `subjects` name ServiceAccounts **with their namespace**; a restored binding
  that still says the old namespace grants the old identity and leaves the new one with
  nothing. Config that holds DNS names (`db.payments.svc.cluster.local`) has the same
  problem.
- **Order the restore.** Namespace and CRDs; ServiceAccounts and RBAC; ConfigMaps and
  Secrets; PVCs and their data; Services; workloads last, so pods start with everything
  they need.
- **Make it repeatable.** A restore that fails half-way must be safe to run again: use
  `kubectl apply` (create or update), not `create`.

### Disaster recovery drills

A backup that has never been restored is a hope. A DR drill restores a real backup into a
scratch namespace or cluster on a schedule, checks the result from the outside (the
service answers, the data is the backed-up data), records how long it took (your real
RTO), and is boring because it's run often. Regulated environments ask for evidence of
these tests, not just of backups.

### Upgrades: API removals

[09/l01](../../09-managed-kubernetes-cloud/l01-gke-and-eks-architecture/) covers how
managed clusters upgrade. The part that breaks tenants is **API removals**: Kubernetes
deprecates API versions and removes them a few releases later (`policy/v1beta1`
PodDisruptionBudget, `autoscaling/v2beta2` HPA, `flowcontrol.apiserver.k8s.io/v1beta3`).
After the upgrade, any manifest, chart or controller still using the old version fails.

- The API server tells you who is still calling deprecated APIs: the metric
  `apiserver_requested_deprecated_apis` and a `Warning:` header on each such request
  (kubectl prints it). Audit logs carry an annotation naming the deprecated API.
- Static checks on manifests and rendered charts (tools such as pluto or kubent) catch
  what hasn't been applied recently.
- GKE surfaces "deprecated API usage" insights and pauses automatic upgrades of clusters
  that still use APIs the next version removes.
- Upgrade the control plane, then nodes (the kubelet may lag the API server by a few minor
  versions, never lead it), then add-ons. Re-test admission policies and webhooks after
  every upgrade: they sit on the request path.

### Platform services, operators and abstractions

Many day-2 tasks are the same task repeated: onboard a tenant, issue a certificate, create
a DNS record, provision a database. Platform teams turn them into services in stages: a
runbook, then a pipeline job, then a **custom resource with a controller** (an operator)
that reconciles the desired state forever. A `Tenant` resource that a controller turns into
the namespace, RBAC, quota and NetworkPolicy bundle ([l01](../l01-multi-tenancy-and-rbac/))
beats a pipeline because it **puts things back** when someone deletes them. The same idea
scales up to app-shaped abstractions (one short `WebService` object expanding into a
Deployment, Service, HPA, PDB and policy), with a cost: the more custom the abstraction,
the less the wider community's knowledge helps, so every abstraction needs docs and a
break-glass path to the raw objects. Module 13 builds controllers; module 15 covers
platform-as-a-product.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l05-try
```

**1. Who is calling deprecated APIs on this cluster?**

```bash
kubectl get --raw /metrics | grep '^apiserver_requested_deprecated_apis'
```

Each line names a group, version and resource requested since the API server started, and
the release that removes it (empty if no removal is scheduled).

**2. Events are short-lived.**

```bash
kubectl -n l05-try run oops --image=busybox:1.36.1-does-not-exist --restart=Never
sleep 20
kubectl -n l05-try get events --sort-by=.lastTimestamp
```

You'll see `Failed`, `ErrImagePull` and `BackOff`. Come back in two hours and they're gone.

**3. A naive copy between namespaces.** Build something to copy, then try:

```bash
kubectl -n l05-try delete pod oops
kubectl -n l05-try create deployment web --image=busybox:1.36.1 -- sleep 3600
kubectl -n l05-try expose deployment web --port 80
kubectl -n l05-try create serviceaccount web
kubectl -n l05-try create role read-cm --verb=get --resource=configmaps
kubectl -n l05-try create rolebinding web-read-cm --role=read-cm --serviceaccount=l05-try:web
kubectl create namespace l05-try-copy
kubectl -n l05-try get deploy,rs,pod,svc,rolebinding,role,sa,cm -o json \
  | jq '.items[].metadata.namespace = "l05-try-copy"' \
  | kubectl apply -f - 2>&1 | grep -v -E 'created|configured' | head
```

Read the errors: a ReplicaSet that "already exists" (the copied Deployment made its own a
moment earlier), the Service's `clusterIP` already allocated, and conflicts (stale
`resourceVersion`s) on the `default` ServiceAccount and `kube-root-ca.crt`, which the new
namespace already has. Now look at what *did* apply:

```bash
kubectl -n l05-try-copy get rolebinding web-read-cm -o jsonpath='{.subjects}{"\n"}'
```

The subject still names the `l05-try` ServiceAccount.

**4. A clean copy.** Strip what the cluster owns, skip what it makes and what controllers
make, and drop the allocations:

```bash
kubectl delete namespace l05-try-copy && kubectl create namespace l05-try-copy
kubectl -n l05-try get deploy,svc,role,rolebinding,sa -o json | jq '
  .items |= map(
    select((.kind == "ServiceAccount" and .metadata.name == "default") | not)
    | del(.status, .metadata.uid, .metadata.resourceVersion, .metadata.creationTimestamp,
          .metadata.managedFields, .metadata.generation, .metadata.annotations)
    | .metadata.namespace = "l05-try-copy"
    | if .kind == "Service" then del(.spec.clusterIP, .spec.clusterIPs) else . end
    | if .kind == "RoleBinding" then .subjects |= map(.namespace = "l05-try-copy") else . end
  )' | kubectl apply -f -
kubectl -n l05-try-copy rollout status deploy/web
kubectl auth can-i get configmaps -n l05-try-copy --as=system:serviceaccount:l05-try-copy:web
```

That handles objects. Volume data, ordering, and making it safe to run twice are the
challenge.

**Clean up:**

```bash
kubectl delete namespace l05-try l05-try-copy
```

## Common mistakes

- **Audit policy with the catch-all before the Secrets rule.** Secret bodies in the audit
  log.
- **Relying on events for last night's incident.** They expired an hour after it.
- **"Git is our backup."** Until someone asks for the database volume, or a Secret value.
- **Backing up pods and ReplicaSets.** The restore creates orphans or duplicates next to
  what the Deployment makes.
- **Copying `clusterIP`, `volumeName` and `resourceVersion`.** Each one fails the restore.
- **Not rewriting RoleBinding subjects.** The restored app runs with no permissions, and an
  identity in the old namespace quietly gains access to the new one.
- **Crash-consistent volume snapshots of a busy database, called a backup.** Add hooks or
  take a logical dump.
- **A restore that has never been tested.** RTO unknown, outcome unknown.
- **Upgrading before checking deprecated API usage.** The Helm chart that still uses a
  removed API fails on the next deploy, mid-incident.

## AWS ↔ GCP

| Need | GKE | EKS |
|---|---|---|
| API audit logs | Cloud Audit Logs (Admin Activity always on; Data Access opt-in) | control-plane logging, `audit` log type, to CloudWatch Logs |
| Managed backup of workloads and volumes | Backup for GKE (backup plans, restore plans, cross-region, CMEK) | Velero (self-managed); AWS Backup where it supports your cluster |
| Volume snapshots | Persistent Disk snapshots via the CSI driver | EBS snapshots via the CSI driver |
| Control plane and etcd | managed by Google; regional clusters replicate across zones | managed by AWS across availability zones |
| Deprecated API detection | deprecation insights; auto-upgrades pause on removed-API usage | upgrade insights in the EKS console and API |

## Check yourself

1. Your audit policy's first rule is `level: Request` for all writes, and the second is
   `level: Metadata` for Secrets. What's wrong?
2. Why can't you restore an etcd snapshot on GKE, and what do you use instead?
3. List four fields or objects a namespace restore must drop or skip, and why for each.
4. A namespace is restored from backup into a new namespace, and the app gets `403` reading
   its ConfigMap. What is the likely cause?
5. Your backups run every 24 hours and a restore takes 3 hours. What are your RPO and RTO,
   and how do you know the RTO is real?
6. How do you find out, before an upgrade, which workloads still use an API the next
   version removes?

<details>
<summary>Answers</summary>

1. First match wins: Secret writes match the `Request` rule and their bodies (the values)
   are logged. Put the Secrets rule first.
2. The provider runs etcd and doesn't expose it. Use an API-level backup: Backup for GKE or
   Velero, which back up selected objects and volume data through the API and storage
   snapshots.
3. Server-owned metadata (`uid`, `resourceVersion`, `managedFields`, `status`): stale or
   meaningless in the new place. Auto-created objects (default ServiceAccount,
   `kube-root-ca.crt`, token Secrets): the namespace makes its own. Controller-owned children
   (ReplicaSets, pods): the Deployment recreates them. Allocations (`spec.clusterIP`, PVC
   `spec.volumeName`): already taken, or bound to another namespace's volume.
4. The RoleBinding's subject still names the ServiceAccount in the old namespace, so the new
   ServiceAccount holds no permissions.
5. RPO up to 24 hours (data written since the last backup is lost); RTO 3 hours, but only if
   you've measured it in a drill, from the backup, end to end.
6. The `apiserver_requested_deprecated_apis` metric and deprecation warnings (or audit
   annotations) for live traffic; static scans of manifests and rendered charts (pluto,
   kubent) for what hasn't been applied recently; on GKE, deprecation insights.

</details>

## The challenge

[challenge/README.md](challenge/README.md): write the backup and restore for a small
service with config, a credential, its own identity and RBAC, and a data volume. The
verifier changes the live service after your backup, restores into a fresh namespace
twice, and checks the result from the outside.

## Further reading

- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 2 "Deployment Models"
  (upgrades, backups, DR), ch. 9 "Observability" (logs, audit, metrics, alerting), ch. 11
  "Building Platform Services" (operators) and ch. 16 "Platform Abstractions".
- Kubernetes docs:
  [Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/),
  [Operating etcd clusters: backing up and restoring](https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/#backing-up-an-etcd-cluster),
  [Deprecated API migration guide](https://kubernetes.io/docs/reference/using-api/deprecation-guide/),
  [Version skew policy](https://kubernetes.io/releases/version-skew-policy/),
  [Volume snapshots](https://kubernetes.io/docs/concepts/storage/volume-snapshots/).
- Velero: <https://velero.io/docs/> (namespace mappings, restore order, file-system backup).
- GKE: [Backup for GKE](https://cloud.google.com/kubernetes-engine/docs/add-on/backup-for-gke/concepts/backup-for-gke),
  [Audit logging](https://cloud.google.com/kubernetes-engine/docs/how-to/audit-logging),
  [Deprecated API insights](https://cloud.google.com/kubernetes-engine/docs/deprecations/viewing-deprecation-insights).
