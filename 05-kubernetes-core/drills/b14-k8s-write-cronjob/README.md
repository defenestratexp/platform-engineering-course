# Kubernetes: the nightly backup ran twice and the reindex never stopped

**Budget:** ~20m  ·  **Needs:** k3d `practice` cluster, kubectl, Python 3
**Module:** [05 Kubernetes core](../../README.md)  ·  **Lesson:** [f07](../../../00-fundamentals/f07-kubernetes-mental-model/)

## The ask

From the DBA team's migration ticket:

> We're moving two cron scripts off the old batch VM. Last month the backup overran, the next
> one started on top of it, and the two of them fought over the dump directory. The reindex
> script hung on a bad shard and retried all weekend. Write both as Kubernetes objects with
> every limit spelled out, so neither can do that again.

Nothing is broken here: this is a **writing** drill. Write the YAML from memory first, then
check `kubectl explain cronjob.spec` and `kubectl explain job.spec` for what you don't
remember.

## The spec

Everything in namespace `drill-b14`.

**CronJob `db-backup`** (in `manifests/db-backup.yaml`)

- Runs daily at 02:15 **Pacific time**: schedule `15 2 * * *`, time zone
  `America/Los_Angeles`.
- Never starts a run while the previous one is still going.
- If the controller misses the start time by more than 5 minutes (300 s), skip that run.
- Keeps the 3 most recent successful Jobs and the 1 most recent failed one.
- Each run (the job template): retries a failed pod at most 2 times; is killed if it runs
  longer than 10 minutes (600 s) in total; is deleted 1 day (86400 s) after it finishes.
- The pod: `restartPolicy: Never`; one container, image `busybox:1.37`, running
  `sh -c "echo 'backup started'; sleep 3; echo 'backup ok'"`; requests `cpu: 10m`,
  `memory: 16Mi`, limit `memory: 32Mi`.

**Job `reindex`** (in `manifests/reindex.yaml`)

- 6 shards, numbered 0 to 5: 6 completions, run 2 at a time, and each pod knows its shard
  number from the `JOB_COMPLETION_INDEX` environment variable. (Which completion mode gives
  you that?)
- Gives up after 1 retry, and is killed if the whole Job runs longer than 120 s.
- The pod: `restartPolicy: Never`; one container, image `busybox:1.37`, running
  `sh -c 'echo "shard $JOB_COMPLETION_INDEX done"; sleep 2'`; same resources as db-backup.

## Setup

```bash
./setup.sh      # recreates an empty drill-b14 namespace
# write both files, then:
kubectl -n drill-b14 apply -f manifests/
```

Runs on the k3d `practice` cluster. You can't wait until 02:15 to test the CronJob:
`kubectl -n drill-b14 create job test-run --from=cronjob/db-backup` runs it now.

## Grading

```bash
./verify.sh
```

Checks the live CronJob's fields, starts a run of it with `create job --from` and waits for
it to complete and log `backup ok`, then checks the reindex Job's fields, that it completed
with 6 succeeded pods, and that shards 0 to 5 each logged exactly once.

Keep notes in `MY-NOTES.md`. Be ready to say out loud: `concurrencyPolicy` Allow vs Forbid vs
Replace; what `startingDeadlineSeconds` prevents after the controller has been down; how
`backoffLimit` and `activeDeadlineSeconds` interact and which wins; `restartPolicy` Never vs
OnFailure for a Job, and what each does to your logs; and why CronJob times without a time
zone have surprised people.

## Rules

- **No AI assistance.**
- Restate the spec before you type.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
