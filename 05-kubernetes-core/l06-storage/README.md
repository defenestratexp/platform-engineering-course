# l06 Storage: volumes, claims, classes and CSI

By the end you can choose the right volume type for a workload, follow a
PersistentVolumeClaim from creation to a mounted directory inside a container, and tell from
the symptoms whether a stuck volume is a provisioning problem or a mount problem.

## Why it matters on a platform team

The platform team owns the StorageClass catalogue that every stateful service uses, and the
on-call pages when it goes wrong: a database pod stuck `Pending` because its claim can't be
provisioned, a pod stuck `ContainerCreating` after a node upgrade because the old node still
holds the disk, or a service that "loses its data" on every restart because the data never
reached the volume. Each of those has a different owner and a different log to read.

## Concepts

### Three kinds of storage in a pod

When a pod starts, three different things are involved, and it helps to keep them apart:

- **The container's writable layer.** The image is read-only; the runtime adds a
  copy-on-write layer on top (overlayfs). Writes land there. It is slow for heavy writes and
  **deleted with the container**: a restart starts from the image again.
- **Node-local volumes** that the kubelet manages: `emptyDir`, and the files it writes for
  ConfigMap, Secret and projected volumes. They live in the pod's directory on the node and
  are **deleted with the pod**.
- **Persistent volumes**: storage that lives outside the pod (a cloud disk, an NFS export, a
  directory on a node managed by a provisioner). It **outlives the pod**, and how long it
  outlives it is a policy decision.

### Volumes in the pod spec

A pod lists **volumes** under `spec.volumes`, and each container **mounts** the ones it
needs with `volumeMounts`:

```yaml
spec:
  volumes:
    - name: scratch
      emptyDir: {}               # deleted with the pod
    - name: data
      persistentVolumeClaim:
        claimName: orders-data   # outlives the pod
  containers:
    - name: app
      volumeMounts:
        - name: scratch
          mountPath: /tmp
        - name: data
          mountPath: /var/lib/orders
```

The `mountPath` is the only thing that connects the volume to the application. If the app
writes to `/var/lib/order` (no `s`), the writes go to the container's writable layer, the
pod runs perfectly, and the data is gone at the next restart. Nothing warns you.

`emptyDir` is the right choice for scratch space, caches and sharing files between containers
in the same pod. `emptyDir.medium: Memory` makes it a tmpfs, which counts against the
container's memory limit; set `sizeLimit` on any `emptyDir` a runaway writer could fill.
`hostPath` mounts a path from the node. It is for node agents (log shippers, CNI and CSI
plugins), never for application data: the data stays behind when the pod moves, and a writable
host path is close to root on the node.

### PersistentVolume, PersistentVolumeClaim, StorageClass

Kubernetes splits persistent storage into three objects so that different people can own
different parts:

- A **PersistentVolume (PV)** is a piece of real storage: its size, how it can be accessed,
  and how to reach it (for example `csi.driver` plus a volume handle). Cluster-scoped.
- A **PersistentVolumeClaim (PVC)** is an application's request: "I need 10Gi, mountable
  read-write by one node, of class `fast`". Namespaced. Pods refer to claims, never to PVs.
- A **StorageClass** describes a kind of storage the cluster offers: which **provisioner**
  creates it, with which parameters (disk type, encryption key, replication), what happens on
  delete, and when to create it.

The **PV controller** in kube-controller-manager **binds** a claim to a volume: one PV, one
PVC, both pointing at each other. A PVC is `Pending` until bound, then `Bound`.

### Dynamic provisioning

Admins rarely create PVs by hand. With **dynamic provisioning**:

1. You create a PVC naming a StorageClass (or none, and the `DefaultStorageClass` admission
   plugin fills in the class marked `storageclass.kubernetes.io/is-default-class: "true"`).
2. The provisioner for that class sees the new claim, creates the real storage, and creates a
   PV describing it.
3. The PV controller binds the two.

On k3d the default class is `local-path`, backed by Rancher's local-path-provisioner. It
creates a directory on one node and a PV with node affinity to that node. It supports only
`ReadWriteOnce` and `ReadWriteOncePod`. It is fine for labs and not highly available: the
pod can never move to another node.

### Access modes

Access modes describe how many **nodes** may mount the volume, which surprises people:

| Mode | Short | Meaning |
|---|---|---|
| `ReadWriteOnce` | RWO | read-write by a single **node** (several pods on that node can share it) |
| `ReadOnlyMany` | ROX | read-only by many nodes |
| `ReadWriteMany` | RWX | read-write by many nodes; needs a shared filesystem (NFS, Filestore, EFS) |
| `ReadWriteOncePod` | RWOP | read-write by a single **pod**, cluster-wide |

A block device such as a cloud disk can't be RWX. Asking for a mode the provisioner can't
deliver leaves the claim `Pending` with a `ProvisioningFailed` event.

### volumeBindingMode: when the disk is created

- **`Immediate`**: provision as soon as the PVC exists. Risky with zonal disks: the disk can
  land in zone A while the pod's other constraints only fit zone B, and the pod never
  schedules.
- **`WaitForFirstConsumer`**: wait until a pod uses the claim. The scheduler picks a node with
  the volume in mind, records it on the PVC (`volume.kubernetes.io/selected-node`), and only
  then does the provisioner create the volume, in the right zone or on the right node.

With `WaitForFirstConsumer`, a PVC that no pod uses stays `Pending` forever with the event
`waiting for first consumer to be created before binding`. That is normal, not a fault.

### Reclaim policy: what happens when the claim is deleted

- **`Delete`**: delete the PV and the real storage. The default for dynamic provisioning.
  Right for scratch and for data the application replicates itself.
- **`Retain`**: keep the PV and the data; the PV goes to `Released` and is not reused
  automatically. An admin cleans it up or re-binds it on purpose. Right for databases and
  anything you can't afford to lose to a mistyped `kubectl delete`.

The policy is copied from the StorageClass to each PV at creation, and you can change it on a
single PV later (`kubectl patch pv ... -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'`).

### StatefulSets and volumeClaimTemplates

A StatefulSet gives each replica a stable identity: a name with an ordinal (`db-0`, `db-1`), a
stable DNS name through a headless Service, and **its own claim** from
`volumeClaimTemplates`. The claim is named `<template>-<statefulset>-<ordinal>`, for example
`data-db-0`. When `db-0` is deleted and recreated, on any node the volume can reach, it
mounts `data-db-0` again.

Things to know:

- **The claim outlives the pod and, by default, the StatefulSet.** Scaling down or deleting
  the StatefulSet leaves the PVCs. `persistentVolumeClaimRetentionPolicy` (`whenDeleted`,
  `whenScaled`: `Retain` or `Delete`) changes that.
- **`volumeClaimTemplates` can't be edited on an existing StatefulSet.** The API server
  refuses with `spec: Forbidden: updates to statefulset spec for fields other than
  'replicas', 'ordinals', 'template', 'updateStrategy', 'revisionHistoryLimit',
  'persistentVolumeClaimRetentionPolicy' and 'minReadySeconds' are forbidden`. To change
  the template you delete the StatefulSet (optionally with `--cascade=orphan` to keep the
  pods running) and create it again.
- **Fixing the template does not fix claims that already exist.** A new pod `db-0` reuses an
  existing `data-db-0` whatever the template now says. A claim created with a wrong class or
  access mode has to be deleted (and its data moved, if it has any).

### CSI: how the storage gets to the node

Storage drivers used to be compiled into Kubernetes. The **Container Storage Interface (CSI)**
moved them out: a driver is a set of containers that speak a standard gRPC API. Its parts:

- **Controller plugin** (usually a Deployment), with sidecars from the Kubernetes project:
  - *external-provisioner* watches PVCs and calls `CreateVolume` / `DeleteVolume`.
  - *external-attacher* watches `VolumeAttachment` objects and calls
    `ControllerPublishVolume` to attach a disk to a node (cloud disks need this; NFS doesn't).
  - *external-resizer* and *external-snapshotter* handle expansion and snapshots.
- **Node plugin** (a DaemonSet on every node). The kubelet calls it over a Unix socket:
  `NodeStageVolume` formats and mounts the device once per node, `NodePublishVolume`
  bind-mounts it into the pod's directory. It runs privileged, with bidirectional mount
  propagation, so the mounts it makes are visible to the host and the kubelet.
- **`CSIDriver`** and **`CSINode`** objects record which drivers exist and which nodes have
  them. The driver name must match everywhere: the StorageClass `provisioner`, the
  `CSIDriver`, the PV's `spec.csi.driver`.

The full path of a new claim used by a new pod, with `WaitForFirstConsumer`:

```
PVC created (Pending) -> pod created -> scheduler picks node, annotates PVC
  -> external-provisioner: CreateVolume -> PV created -> PV controller binds
  -> attach/detach controller: VolumeAttachment -> external-attacher: ControllerPublish
  -> kubelet: NodeStage + NodePublish -> container starts
```

This split tells you where to look:

| Symptom | Stage | Look at |
|---|---|---|
| PVC `Pending`, pod `Pending`, `ProvisioningFailed` event | provisioning | PVC events, provisioner logs, StorageClass |
| PVC `Bound`, pod `ContainerCreating`, `FailedAttachVolume` / `Multi-Attach error` | attach | `VolumeAttachment` objects, controller plugin logs |
| PVC `Bound`, pod `ContainerCreating`, `FailedMount` | mount | pod events, kubelet and node plugin logs on that node |

`Multi-Attach error for volume ... Volume is already exclusively attached to one node` is the
classic after a node dies or an upgrade drains too fast: the old node never detached the disk.

### Snapshots and expansion

- **Snapshots.** With the snapshot CRDs and controller installed and a driver that supports
  them, a `VolumeSnapshot` (of class `VolumeSnapshotClass`) captures a PVC. A new PVC with
  `dataSource: {kind: VolumeSnapshot, name: ..., apiGroup: snapshot.storage.k8s.io}` restores
  it. A PVC can also clone another PVC the same way. `local-path` does not support snapshots.
- **Expansion.** If the StorageClass has `allowVolumeExpansion: true`, you raise
  `spec.resources.requests.storage` on the PVC. The resizer grows the volume, then the
  filesystem is grown, online for most drivers today. Shrinking is not supported. For
  StatefulSets, edit each PVC; the template change alone does nothing for existing claims.

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l06-try
kubectl config set-context --current --namespace l06-try
kubectl get storageclass
```

**1. Watch WaitForFirstConsumer.**

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: demo }
spec:
  accessModes: [ReadWriteOnce]
  resources: { requests: { storage: 64Mi } }
EOF
kubectl get pvc demo
kubectl describe pvc demo | tail -3
```

`Pending`, with `waiting for first consumer to be created before binding`. Note that
`storageClassName` was filled in for you: `kubectl get pvc demo -o jsonpath='{.spec.storageClassName}'`.

**2. Give it a consumer and see what happens.**

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata: { name: writer }
spec:
  containers:
    - name: c
      image: busybox:1.37
      command: [sh, -c, 'date >> /data/log; sleep 3600']
      volumeMounts: [{ name: d, mountPath: /data }]
  volumes:
    - name: d
      persistentVolumeClaim: { claimName: demo }
EOF
kubectl wait --for=condition=Ready pod/writer --timeout=60s
kubectl get pvc demo
kubectl get pv "$(kubectl get pvc demo -o jsonpath='{.spec.volumeName}')" -o yaml | grep -A8 nodeAffinity
```

The claim is `Bound`, and the PV is pinned to one node by `nodeAffinity`.

**3. Data survives the pod, not the claim.**

```bash
kubectl delete pod writer
# re-create it with the same manifest as above, then:
kubectl exec writer -- cat /data/log
```

Two lines: one from each pod. Now look at the reclaim policy (`kubectl get pv`), delete the
pod and the claim, and check `kubectl get pv` again: with `Delete`, the PV is gone.

**4. Ask for something the class can't do.**

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: shared }
spec:
  accessModes: [ReadWriteMany]
  resources: { requests: { storage: 64Mi } }
EOF
kubectl run user --image=busybox:1.37 --overrides='{"spec":{"volumes":[{"name":"s","persistentVolumeClaim":{"claimName":"shared"}}],"containers":[{"name":"user","image":"busybox:1.37","command":["sleep","3600"],"volumeMounts":[{"name":"s","mountPath":"/s"}]}]}}'
sleep 10; kubectl describe pvc shared | tail -4
```

`ProvisioningFailed` with the provisioner's reason (local-path only does RWO and RWOP). The pod
stays `Pending`. Delete both.

**5. Try to edit a StatefulSet's claim template.** Create a small StatefulSet with a
`volumeClaimTemplates` entry, then `kubectl edit` it and change the requested size. Read the
`Forbidden` message carefully: it lists the fields you *can* change.

**Clean up:**

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace l06-try
```

## Common mistakes

- **Wrong `mountPath`.** The app writes beside the volume, not into it. Pod healthy, data gone
  on restart. Check with `kubectl exec <pod> -- df -h <path>` or `mount | grep <path>`: a
  real volume shows up as its own mount.
- **Using `emptyDir` "to get it running".** It does run. It also deletes the data with every
  pod.
- **Reading RWO as "one pod".** It's one node. Two pods on the same node can both write.
  Use `ReadWriteOncePod` for a guaranteed single writer.
- **Fixing the StatefulSet template and forgetting the old claims.** The pod keeps mounting
  (or waiting for) the claim made from the old template.
- **Treating `Pending` with `WaitForFirstConsumer` as broken.** Nothing uses the claim yet.
- **`reclaimPolicy: Delete` on a database class.** One `kubectl delete pvc` (or a namespace
  delete, or a GitOps prune) and the disk is gone.
- **Expecting a resize without `allowVolumeExpansion`.** The PVC edit is refused:
  `only dynamically provisioned pvc can be resized and the storageclass that provisions the
  pvc must support resize`.

## Practice more

- [drills/b9-k8s-statefulset-pending](../drills/b9-k8s-statefulset-pending/): a StatefulSet
  pod that never starts, and an edit the API server refuses.

## AWS ↔ GCP

| Need | EKS | GKE |
|---|---|---|
| Block disk, RWO | EBS CSI driver (`ebs.csi.aws.com`), class `gp3` | Persistent Disk CSI (`pd.csi.storage.gke.io`), classes `standard-rwo`, `premium-rwo`; Hyperdisk classes |
| Zone failover for a disk | none for EBS: a volume lives in one AZ; replicate at the app layer | regional PD (`replication-type: regional-pd`) |
| Shared filesystem, RWX | EFS CSI driver (`efs.csi.aws.com`) | Filestore CSI (`filestore.csi.storage.gke.io`) |
| Object storage as files | Mountpoint for Amazon S3 CSI driver | Cloud Storage FUSE CSI driver |
| Snapshots | `VolumeSnapshotClass` for EBS CSI | `VolumeSnapshotClass` for PD CSI; Backup for GKE |
| Encryption with your key | `kmsKeyId` parameter | `disk-encryption-kms-key` parameter (CMEK) |

On both, use `WaitForFirstConsumer` for zonal disks, and remember a disk never crosses a
region: cross-region recovery is snapshots, backups or application replication.

## Check yourself

1. A PVC with `WaitForFirstConsumer` has been `Pending` for an hour. Is something broken?
2. A PVC is `Bound` but its pod sits in `ContainerCreating`. Provisioning or mounting? Where
   do you look?
3. Why might `Immediate` binding make a pod unschedulable on a multi-zone cluster?
4. You delete a StatefulSet and create it again with a different `storageClassName` in the
   template. Pod `db-0` still uses the old class. Why?
5. Two pods on the same node both mount a `ReadWriteOnce` claim and both write. Is that a bug
   in Kubernetes?
6. Which reclaim policy would you put on a class for Postgres, and why?

<details>
<summary>Answers</summary>

1. Not necessarily: it waits for a pod to use it. Check whether any pod references the claim.
   If one does and is `Pending`, read the pod's scheduling events and the PVC's events.
2. Mounting (or attaching): provisioning already succeeded. Read the pod's events
   (`FailedAttachVolume`, `Multi-Attach error`, `FailedMount`), then `VolumeAttachment`
   objects, then the kubelet and CSI node plugin logs on that node.
3. The volume is created before the scheduler has chosen a node, possibly in a zone where the
   pod's other requirements (node affinity, capacity, taints) can't be met. A zonal disk can't
   follow the pod to another zone.
4. The claim `data-db-0` still exists from before, and a StatefulSet reuses an existing claim
   with the expected name. Delete (or migrate) the old claim.
5. No. RWO limits the number of nodes, not pods. Use `ReadWriteOncePod` to limit it to one pod.
6. `Retain`, so deleting the claim (by mistake, by a namespace delete, or by a GitOps prune)
   leaves the volume and its data in place for a person to deal with.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a StatefulSet that never fully starts and
forgets its data on every restart. Fix it so all replicas run and their data survives.

## Further reading

- *Core Kubernetes* (Vyas & Love), ch. 7 "Pod storage and the CSI" and ch. 8 "Storage
  implementation and modeling".
- Volumes: <https://kubernetes.io/docs/concepts/storage/volumes/>
- Persistent volumes (binding, reclaim, access modes, expansion):
  <https://kubernetes.io/docs/concepts/storage/persistent-volumes/>
- Storage classes: <https://kubernetes.io/docs/concepts/storage/storage-classes/>
- StatefulSets, including PVC retention:
  <https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/>
- Volume snapshots: <https://kubernetes.io/docs/concepts/storage/volume-snapshots/>
- CSI design and the sidecar containers: <https://kubernetes-csi.github.io/docs/>
