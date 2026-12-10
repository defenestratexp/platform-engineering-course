# l05 etcd, resourceVersion and watches

By the end you can explain what etcd does for the cluster and why it is sized the way it is,
use `resourceVersion` to make a safe read-modify-write against the API, and resume a watch
from where you left off without missing or repeating a change.

## Why it matters on a platform team

Every controller, operator and deploy tool you will write or run is a client of the same
store, and they all share its rules. Tools that ignore `409 Conflict` lose other people's
writes. Tools that list everything every few seconds instead of watching put load on the API
server for the whole fleet. When the control plane is slow, it is very often etcd's disk, and
the symptoms show up far away from etcd.

## Concepts

### What etcd is for

**etcd** is a small, strongly consistent key/value database. It is the only place a
Kubernetes cluster keeps state. The API server is its only client: the scheduler, the
controllers and every kubelet read and write objects through the API server, which turns
each request into etcd reads and writes.

Two features made etcd the right fit:

- **Consistency.** When a write returns, every later read sees it. Two controllers never act
  on different versions of the truth.
- **Watch.** A client can ask "tell me about every change under this key prefix after
  revision N". Kubernetes is built on that: components learn about work by watching, not by
  polling.

etcd is for coordination data, not bulk data. A single request is limited to about 1.5 MiB
by default, and the whole database has a size quota (2 GiB by default, 8 GiB is the practical
ceiling). Every member holds a full copy; there is no sharding. That is why a giant
ConfigMap, or a Helm release with a huge chart, hurts everyone.

### Raft and quorum

An etcd cluster is a few **members** (servers) that agree on one ordered log of writes using
the **Raft** consensus protocol:

1. One member is the **leader**. All writes go to it; a follower that receives a write
   forwards it.
2. The leader appends the write to its log and sends it to the followers.
3. Once a **majority** of all members (the leader included) has written the entry to disk,
   the entry is **committed** and the client gets its answer.
4. Followers expect regular heartbeats from the leader. If heartbeats stop for longer than
   the election timeout, a follower starts an **election**. Only a member whose log is at
   least as complete as the majority's can win.

A majority is called a **quorum**. The arithmetic decides cluster size:

| Members | Quorum | Failures tolerated |
|---|---|---|
| 1 | 1 | 0 |
| 3 | 2 | 1 |
| 4 | 3 | 1 |
| 5 | 3 | 2 |

Four members tolerate no more failures than three, but there is one more machine that can
fail and one more copy every write must wait for. So clusters run 3 members, or 5 when they
need to survive two failures (for example, a zone outage during a node upgrade). More than 5
makes writes slower for little gain.

### Consistency over availability

When a network split leaves no side with a quorum, etcd **stops accepting writes** rather than
let two sides diverge. In CAP terms it is a CP system. For Kubernetes that is the right call: a
controller acting on a stale replica count, or two schedulers placing the same pod, would be
worse than a pause. What users see during an election or a quorum loss is the API server
timing out or returning errors on writes; running containers keep running, because the
kubelet doesn't need etcd to keep an existing pod alive.

### Keys: `/registry/...`

The API server stores each object as one key:

```
/registry/<resource>/<namespace>/<name>        namespaced objects
/registry/<resource>/<name>                    cluster-scoped objects
```

For example `/registry/configmaps/shop/app-config` or `/registry/namespaces/shop`. Most
built-in kinds use just the resource name whatever their API group
(`/registry/deployments/shop/web`), while custom resources include their group
(`/registry/example.com/widgets/shop/blue`). The value is the
serialized object (protobuf for built-in types, JSON for custom resources), or ciphertext if
encryption at rest is turned on for that resource. Nothing in etcd itself knows these are
Kubernetes objects; the API server hides etcd behind a small storage interface (get, list,
create, update, delete, watch). That is how k3s can swap etcd for **kine**, a shim that offers
the same interface on top of SQLite, MySQL or Postgres. The k3d `practice` cluster uses kine
on SQLite by default, so you won't find etcd there, but everything in the rest of this lesson
about the API behaves the same.

### Revisions and `resourceVersion`

etcd keeps a single, cluster-wide **revision** counter. Every write increments it, and each key
remembers the revision at which it last changed (this is MVCC: multi-version concurrency
control; old versions stay readable until they are compacted).

The API server exposes that number as `metadata.resourceVersion`. Treat it as **opaque**: you
may compare two values for equality and pass them back to the server, but don't do arithmetic
on them or assume they are numbers. The API contract only promises that a changed object gets
a different `resourceVersion`.

### Optimistic concurrency: 409 Conflict

Kubernetes has no locks. Instead, an update can carry the `resourceVersion` it was based on.
The API server turns that into an etcd transaction: "write this, but only if the key is still
at revision R". If someone else wrote in between, the transaction fails and you get:

```
HTTP 409 Conflict
Operation cannot be fulfilled on configmaps "counter": the object has been modified;
please apply your changes to the latest version and try again
```

The correct client behaviour is a **retry loop**: read the object fresh, apply your change to
what you just read, write it back with the new `resourceVersion`, and on 409 start again. Every
controller does this (client-go even ships a helper for it, `retry.RetryOnConflict`).

Which `kubectl` verbs send a `resourceVersion`?

| Verb | Precondition sent? | Under concurrent writers |
|---|---|---|
| `kubectl replace -f obj.json` | yes, if the object you send has `metadata.resourceVersion` | conflicts are detected |
| `kubectl patch` (merge or strategic) | no, unless your patch includes `metadata.resourceVersion` | last writer wins |
| `kubectl apply` (client-side) | no | last writer wins |
| `kubectl apply --server-side` | ownership conflicts, not version conflicts | per-field ownership |
| `kubectl edit` | yes | you get a conflict and your edit is saved to a temp file |

So "read a value, add one, patch it back" from two terminals at once silently loses updates:
both read 7, both write 8.

### Watches, list-then-watch, and 410 Gone

A **watch** is an HTTP request that never finishes on its own. You add `watch=true` to a list
URL and the server streams one JSON object per line, each an **event**:

```json
{"type":"ADDED","object":{...}}
{"type":"MODIFIED","object":{...}}
{"type":"DELETED","object":{...}}
{"type":"BOOKMARK","object":{"metadata":{"resourceVersion":"..."}}}
{"type":"ERROR","object":{"kind":"Status","code":410,"reason":"Expired",...}}
```

The `resourceVersion` query parameter sets where the stream starts. The standard client
pattern, used by every informer in client-go, is **list-then-watch**:

1. **List** the collection. The response's `metadata.resourceVersion` is the point in time
   the list represents.
2. **Watch** with `resourceVersion=<that value>`. You get every change *after* the list, with
   no gap and no overlap.
3. As events arrive, remember the `resourceVersion` of the last one you processed.
4. Watches end (server timeouts, load balancers, restarts). **Resume** by watching again from
   the last `resourceVersion` you saw.
5. If the server says **410 Gone** (`reason: Expired`, "too old resource version"), the history
   you asked for no longer exists. Go back to step 1 and relist.

Why 410 happens: the API server answers watches from an in-memory **watch cache** that holds a
window of recent changes, and etcd itself throws away old revisions when it **compacts**. A
client that was disconnected for a long time, or that passes a stale value, falls off the end.
A client that treats 410 as fatal, or worse ignores it and keeps retrying the same value, is a
classic bug. **Bookmarks** (`allowWatchBookmarks=true`) exist to keep a quiet watcher's
`resourceVersion` fresh, so that a reconnect after a quiet hour doesn't land outside the window.

Two more rules for the `resourceVersion` parameter:

- On a **watch**, leaving it unset (or `""`) means "start with the current state as synthetic
  ADDED events, then stream changes". `"0"` means "start from any recent state", which may be
  served from cache.
- On a **get or list**, unset means "the latest, read from etcd" (a consistent read), while
  `"0"` allows a possibly stale answer from the watch cache. Big list calls with
  `resourceVersion=0` are much cheaper for the API server, and are what informers do.

### Compaction and defragmentation

Because etcd keeps old versions, the database grows forever unless something trims it.

- **Compaction** discards all versions older than a chosen revision. The API server asks etcd
  to compact on a timer (every 5 minutes by default, `--etcd-compaction-interval`). After a
  compaction, watches that ask for older revisions get the 410 above.
- Compaction frees space *inside* the database file but doesn't shrink the file.
  **Defragmentation** (`etcdctl defrag`) rewrites it to give space back to the filesystem. It
  blocks the member while it runs, so do members one at a time and never all at once.
- If the database reaches its quota, etcd raises a `NOSPACE` alarm and becomes read-only: the
  whole cluster stops accepting writes. Recovery is compact, defrag, then `etcdctl alarm
  disarm`.

### Backup and restore

On a self-managed control plane (kubeadm, for example), etcd backup is your job:

```bash
# on a control-plane node, with the etcd client certificates
etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /var/backups/etcd-$(date +%F).db

etcdutl snapshot status /var/backups/etcd-2026-01-15.db -w table
```

A **restore** builds a brand new data directory from the snapshot (`etcdutl snapshot restore
--data-dir /var/lib/etcd-restored`), then you point etcd at it and restart. Restore resets the
cluster's memory to the snapshot moment: objects created afterwards are gone and anything
running that the snapshot doesn't know about will be cleaned up by controllers. Two warnings:
a snapshot contains every Secret in the cluster, so encrypt and restrict backups; and a backup
you have never restored is a hope, not a backup.

### Performance: it's the disk

A write is acknowledged only after a quorum has written it to its **write-ahead log** and
called `fsync`. So write latency is set by disk sync latency, plus the network round trip to
the slowest member in the quorum. CPU and RAM rarely matter; the disk does.

The metrics that tell you:

- `etcd_disk_wal_fsync_duration_seconds` (histogram): the p99 should stay in the low tens of
  milliseconds on SSDs. Watch the slow buckets grow over time.
- `etcd_disk_backend_commit_duration_seconds`: the same idea for the database file.
- `etcd_server_leader_changes_seen_total`: rising means members are missing heartbeats,
  often because of slow disks.
- `etcd_mvcc_db_total_size_in_bytes`: growth toward the quota.

A slow etcd rarely announces itself. You see `kubectl` taking seconds, controllers losing
their leader-election leases and restarting, and EndpointSlices lagging behind pod changes.

### What managed control planes hide

On **GKE** and **EKS** you never see etcd. The provider runs the members (across three zones
for a regional GKE cluster or for EKS), does backups, compaction, defragmentation, upgrades and
encryption of the underlying disks. You can't run `etcdctl` and you can't restore a snapshot.
What stays your problem:

- **Object size and count.** Huge objects and millions of small ones (runaway Events, custom
  resources, old ReplicaSets with a large `revisionHistoryLimit`) still slow the API server.
  The `apiserver_storage_objects` metric is visible on both.
- **Client behaviour.** List-heavy tools and controllers that don't use watches still load the
  managed control plane, and the provider will throttle you (API Priority and Fairness).
- **Recovery.** Without etcd access, recovering cluster state means re-applying it from Git
  (GitOps) plus a backup product for resources and volumes (Backup for GKE, or Velero / AWS
  Backup on EKS).
- **Secrets at rest.** Both offer envelope encryption of Secrets with your own KMS key (GKE
  application-layer secrets encryption with Cloud KMS; EKS envelope encryption with AWS KMS).

## Try it

Use the k3d `practice` cluster and a scratch namespace:

```bash
kubectl config use-context k3d-practice
kubectl create namespace l05-try
kubectl -n l05-try create configmap counter --from-literal=count=0
```

**1. Watch resourceVersion move.**

```bash
kubectl -n l05-try get cm counter -o jsonpath='{.metadata.resourceVersion}{"\n"}'
kubectl -n l05-try patch cm counter --type merge -p '{"data":{"count":"1"}}'
kubectl -n l05-try get cm counter -o jsonpath='{.metadata.resourceVersion}{"\n"}'
```

The second value is different. Patch again with the same value (`"count":"1"`) and check:
the version doesn't change, because the API server skips writes that change nothing.

**2. Provoke a 409.**

```bash
kubectl -n l05-try get cm counter -o json > /tmp/counter-old.json
kubectl -n l05-try patch cm counter --type merge -p '{"data":{"count":"2"}}'
kubectl replace -f /tmp/counter-old.json
```

The `replace` fails with `the object has been modified; please apply your changes to the latest
version and try again`, because the file still carries the old `resourceVersion`. Remove the
field and try again: `jq 'del(.metadata.resourceVersion)' /tmp/counter-old.json | kubectl replace -f -`
succeeds and silently puts `count` back to `1`. That is a lost update, done on purpose.

**3. Lose updates for real.** Run a naive read-add-patch loop from four shells at once:

```bash
naive() {
  for i in $(seq 10); do
    n=$(kubectl -n l05-try get cm counter -o jsonpath='{.data.count}')
    kubectl -n l05-try patch cm counter --type merge -p "{\"data\":{\"count\":\"$((n+1))\"}}" >/dev/null
  done
}
kubectl -n l05-try patch cm counter --type merge -p '{"data":{"count":"0"}}'
for w in 1 2 3 4; do naive & done; wait
kubectl -n l05-try get cm counter -o jsonpath='{.data.count}{"\n"}'
```

Forty increments ran. Expect a number well below 40.

**4. Stream a watch with the raw API.** In one terminal:

```bash
kubectl get --raw "/api/v1/namespaces/l05-try/configmaps?watch=true&fieldSelector=metadata.name%3Dcounter" \
  | jq -c '{type, rv: .object.metadata.resourceVersion, count: .object.data.count}'
```

The first event is an `ADDED` for the current state (no `resourceVersion` was given). In
another terminal, patch the counter a few times and watch `MODIFIED` events arrive. Stop the
watch with Ctrl-C.

**5. Resume from a resourceVersion.** Note the current version, make three changes with no
one watching, then start a watch from the noted version:

```bash
RV=$(kubectl -n l05-try get cm counter -o jsonpath='{.metadata.resourceVersion}')
for n in 100 101 102; do kubectl -n l05-try patch cm counter --type merge -p "{\"data\":{\"count\":\"$n\"}}" >/dev/null; done
kubectl get --raw "/api/v1/namespaces/l05-try/configmaps?watch=true&fieldSelector=metadata.name%3Dcounter&resourceVersion=$RV&timeoutSeconds=5" \
  | jq -c '{type, rv: .object.metadata.resourceVersion, count: .object.data.count}'
```

You get exactly the three changes you missed, in order, and the stream ends after 5 seconds
because of `timeoutSeconds`.

**6. Fall off the end of history.**

```bash
kubectl get --raw "/api/v1/namespaces/l05-try/configmaps?watch=true&resourceVersion=1&timeoutSeconds=5"
```

The stream is a single `ERROR` event: `"too old resource version: 1 (...)"`, `"code":410`. Note
that the HTTP request itself succeeded; the 410 is inside the stream. A client must look at
each event's `type`.

**Clean up:** `kubectl delete namespace l05-try`.

## Common mistakes

- **Read, modify, patch, no retry.** Works on your laptop, loses writes under real concurrency.
  The symptom is a counter, a list or an annotation that is "sometimes wrong".
- **Retrying a 409 with the same body.** The body still carries the stale `resourceVersion`;
  it will fail forever. Re-read, re-apply the change, then write.
- **Stripping `resourceVersion` to make the error go away.** The error goes away and so does
  the protection. You now overwrite whatever the other writer did.
- **Treating `resourceVersion` as a number.** Comparing with `<` or adding one to it works on
  today's backend and breaks on another. Only equality and "pass it back" are promised.
- **Ignoring `ERROR` events in a watch stream.** The connection stays up and returns nothing
  useful, so the watcher looks healthy while it has stopped seeing changes.
- **Relisting on every disconnect.** Correct but expensive at scale. Resume from the last
  `resourceVersion`, and relist only on 410.
- **An even number of etcd members.** Four members tolerate one failure, same as three.
- **Defragmenting every member at once.** Each member blocks while defragmenting; all of them
  together is an outage.

## AWS ↔ GCP

| Concern | EKS | GKE |
|---|---|---|
| etcd members | managed, spread over three AZs, invisible | managed; zonal clusters have one control plane replica, regional clusters replicate across three zones |
| Backups of etcd | provider's job, no restore access | provider's job, no restore access |
| Your cluster-state backup | GitOps plus Velero or AWS Backup for EKS | GitOps plus Backup for GKE |
| Secrets encryption with your key | envelope encryption with AWS KMS | application-layer secrets encryption with Cloud KMS |
| What you can watch | API server metrics such as `apiserver_storage_objects` | the same metrics, plus control-plane metrics in Cloud Monitoring |

## Check yourself

1. Why do etcd clusters have 3 or 5 members and not 4 or 6?
2. Two `kubectl patch` calls race to increment a value and one increment is lost. Why didn't
   the API server stop it, and what would?
3. Your watch disconnects. What do you do, and what do you do if the reconnect returns 410?
4. A watch request returns HTTP 200 but the first line has `"type":"ERROR"` and code 410. What
   does that mean?
5. Users say `kubectl` is slow and controllers keep restarting with "leader election lost". The
   API server's CPU is low. Where do you look first on a self-managed cluster?
6. On GKE you can't touch etcd. Name two etcd-related things that are still your problem.

<details>
<summary>Answers</summary>

1. A write needs a majority. With 4 the majority is 3, so it tolerates 1 failure, same as 3
   members, while adding another machine that can fail and another copy to wait for. 5
   tolerates 2.
2. A merge patch without `metadata.resourceVersion` has no precondition, so each write is
   accepted as the new value. An update that carries the `resourceVersion` it was based on
   (`kubectl replace` with the object you read, or a patch that includes
   `metadata.resourceVersion`) gets a 409 if someone wrote in between; then re-read and retry.
3. Watch again from the `resourceVersion` of the last event you processed. On 410, the
   history is gone: list again to get a fresh state and version, then watch from that.
4. The server accepted the request but cannot serve the history you asked for: the
   `resourceVersion` is older than the watch cache or the compacted etcd history. Relist.
5. etcd's disk: WAL fsync duration and backend commit duration, then leader changes. Slow
   fsync means slow writes, missed heartbeats and elections, and lease renewals that time out.
6. Any two of: object size and count (large objects, runaway Events or custom resources);
   clients that list instead of watch; recovering cluster state (GitOps, Backup for GKE);
   encryption of Secrets with a customer-managed key.

</details>

## The challenge

[challenge/README.md](challenge/README.md): write a counter updater that never loses an
increment under concurrent writers, and a watcher that resumes from a `resourceVersion` and
handles 410 correctly.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 12 "etcd and the control plane".
- Operating etcd clusters for Kubernetes (backup, restore, sizing):
  <https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/>
- Resource versions and the semantics of get, list and watch:
  <https://kubernetes.io/docs/reference/using-api/api-concepts/#resource-versions>
- Efficient detection of changes (watches, bookmarks, 410 Gone):
  <https://kubernetes.io/docs/reference/using-api/api-concepts/#efficient-detection-of-changes>
- Concurrency control and consistency (API conventions):
  <https://github.com/kubernetes/community/blob/master/contributors/devel/sig-architecture/api-conventions.md#concurrency-control-and-consistency>
- Encrypting confidential data at rest:
  <https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/>
- etcd documentation, FAQ on cluster size and failure tolerance: <https://etcd.io/docs/>
