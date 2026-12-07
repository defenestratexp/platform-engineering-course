# l06 challenge: the note store that forgets

**Type:** break/fix. **Time:** 30-50 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`). Everything lives in namespace `m05-l06`.

## The ticket

> **DATA-219** · Priority: high
>
> We moved `notes` (StatefulSet, 2 replicas) to the practice cluster with
> `manifests/notes.yaml`. Since then `notes-0` has been `Pending` and `notes-1` has never
> appeared at all. On the old cluster we had a different problem: every time a pod
> restarted, its notes were gone, even though "it has a persistent volume". The app keeps
> everything under `/data` (that's `DATA_DIR`) and we can't change the image.
>
> Someone suggested switching the volume to `emptyDir` so the demo works. Please don't.

## Setup

```bash
./setup.sh
```

## Done when

- StatefulSet `notes` in `m05-l06` runs at least 2 replicas, all Ready.
- In every replica, `/data` is backed by that replica's own Bound PersistentVolumeClaim.
- Data written to `/data` in each replica is still there after its pod is deleted and
  recreated.
- `./verify.sh` prints PASS. It writes a marker into every replica, deletes all the pods,
  waits for them to come back and reads the markers.

## Rules

- Find out what the cluster is telling you (`get`, `describe`, events on the pod **and**
  on the claim) before you edit anything. Note which component reported each problem.
- Keep the class the cluster provides by default; don't install another provisioner.
- Fix the live objects however you would in real life. Fixing `manifests/notes.yaml` too,
  so a re-apply doesn't bring the faults back, is the professional finish.
- When something you change is refused, read the refusal; it tells you what you can do.

## Clean up

```bash
./teardown.sh
```

It deletes the namespace, which takes the claims and their volumes with it.
