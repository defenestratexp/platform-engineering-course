# l05 challenge: the restore drill

**Type:** build to a contract. **Time:** 60-90 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`) with its default `local-path` StorageClass, `jq`, bash.
Namespaces `m07-l05` (the live service) and `m07-l05-restore` (where restores go).

## The ticket

> **OPS-540** · Priority: medium · Quarterly DR test
>
> The DR control says every tier-2 service has a tested backup and restore procedure.
> `notes` doesn't: it predates the backup tooling rollout, and the auditors want a working
> procedure and a recorded drill this quarter. We can't install the backup tool on this
> cluster before the audit, so write the procedure as two scripts. They'll run in a drill
> that restores into a fresh namespace while the original keeps running.

## Setup

```bash
./setup.sh
```

It deploys `notes` to `m07-l05` (see `manifests/notes.yaml`) and writes data to its volume:
`index.html`, which the service serves over HTTP, and `archive/2026-q3.txt`. It copies two
skeletons to `work/`. Read the manifest: everything in it, plus the Secret `notes-token`
that setup created separately, is part of the service.

## The contract

Write two executable scripts in `work/`. Both use the kube context in `$KUBE_CONTEXT`
(default `k3d-practice`).

`work/backup.sh <namespace> <backup-dir>`

- Writes into `<backup-dir>` everything needed to rebuild the service: its objects **and
  the contents of its volume**.
- A restore must need nothing but the backup directory: by the time it runs, the live
  service may have changed or be gone.

`work/restore.sh <backup-dir> <target-namespace>`

- Creates the namespace if it doesn't exist and rebuilds the service there from the backup.
- Exits 0 when done. **Running it a second time also exits 0** and leaves one copy of
  everything.

The restored service must:

- serve the **backed-up** `index.html` through its Service (`http://notes/index.html` from
  inside the namespace), with the **backed-up** `archive/2026-q3.txt` on its volume;
- have the **backed-up** ConfigMap and Secret values;
- run as its own `notes` ServiceAccount, which can read ConfigMaps in the **new**
  namespace, with no RoleBinding still pointing at the old one;
- contain no copied runtime objects: one active ReplicaSet, only owned pods, the right
  number of them, no ServiceAccount token Secrets brought over.

## Done when

`./verify.sh` prints PASS. It runs your backup, then **changes the live service's config,
token and data**, deletes `m07-l05-restore`, runs your restore into it twice, and checks
everything above from the outside. At the end it puts the live service back as it was. It
takes one to three minutes.

## Rules

- No AI assistance. `kubectl get -o json`, `jq`, `kubectl exec`, `kubectl cp` and the
  Kubernetes docs are enough. Don't install Velero or other tools into the cluster.
- Leave `m07-l05` running and unchanged; `verify.sh` restores it after its own changes.
- Your scripts may create temporary pods in either namespace, as long as they clean them
  up.

## Clean up

```bash
./teardown.sh
```

It deletes both namespaces (and with them the volumes). It leaves `work/` alone.
