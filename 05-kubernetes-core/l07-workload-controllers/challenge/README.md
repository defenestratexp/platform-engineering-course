# l07 challenge: four controllers, one contract

**Type:** build to a contract. **Time:** 45-75 minutes (verify takes about 3 minutes to
run). **Needs:** k3d cluster `practice` (`kubectl` context `k3d-practice`). Everything lives
in namespace `m05-l07`.

## The ticket

> **PLAT-517** · Priority: medium
>
> The analytics team is moving three things onto the platform and wants them done properly
> this time: the nightly sharded export, the weekday report, and the `web` front end. Last
> quarter the export retried a corrupt shard for a whole weekend, two reports ran on top of
> each other, a deploy dropped `web` to half capacity at peak, and a node upgrade stalled for
> an hour on `web`'s disruption budget. Please write the manifests to the spec below.

## Setup

```bash
./setup.sh
```

Creates `m05-l07`, ConfigMap `shard-kit` (the shard worker, `kit/run.sh`), and an empty
`work/` directory. Write your manifests there. **`verify.sh` applies and runs them itself**,
so the files are what gets graded, not whatever happens to be live.

## The spec

**`work/shards.yaml`: one Job named `shards`**

- Processes 6 shards, numbered 0 to 5, 3 at a time. Each pod handles one shard and must know
  which one.
- Each pod runs the worker from ConfigMap `shard-kit`: mount it at `/kit` and run
  `sh /kit/run.sh`, image `busybox:1.37`. Read `kit/run.sh` for its exit codes.
- Exit code 42 means the shard's input is corrupt. Retrying can't help: the whole Job must
  fail straight away, without retrying that shard.
- Any other failure is temporary. Each shard has its own retry budget of 2 retries (3 tries in
  total). A shard that keeps failing must not use up the others' retries or stop them; the
  Job then ends failed and reports which shards failed.
- The whole Job gives up after 5 minutes, and a finished Job cleans itself up 10 minutes after
  it finishes.

**`work/report.yaml`: one CronJob named `report`**

- Runs at 06:30, Monday to Friday, Chicago time (`America/Chicago`).
- Never starts while the previous run is still going.
- A run that would start more than 10 minutes late is skipped.
- Keeps the last 2 successful and the last 2 failed runs.
- A failed run is retried once. A run is stopped after 15 minutes.
- The run itself: image `busybox:1.37`, prints `report generated`.

**`work/web.yaml`: Deployment `web` and a PodDisruptionBudget**

- 4 replicas of `nginxinc/nginx-unprivileged:1.27-alpine`, which serves HTTP on port 8080.
  Pods labelled `app.kubernetes.io/name: web`.
- A pod only counts as available once it answers HTTP on 8080 and has been ready for 5
  seconds.
- A rollout never has fewer than 4 available pods, and never more than 5 pods in total.
- Keeps 3 old revisions for rollback.
- A node drain may evict one `web` pod at a time: never two, and never zero.

## Done when

`./verify.sh` prints PASS. It runs the shard Job three times (clean, with a corrupt shard,
with a shard that keeps failing), checks the CronJob and starts a run of it, triggers a
rollout of `web` while measuring available pods, and checks the disruption budget with a
dry-run eviction.

## Rules

- Write the YAML yourself. `kubectl explain job.spec.podFailurePolicy` and friends are
  allowed and encouraged; generators that write it for you are not.
- Before running `verify.sh`, apply your files and try them: run the Job, watch it with
  `kubectl get pods -w`, and predict what each scenario will do.
- Don't edit `verify.sh` or `kit/run.sh`.

## Clean up

```bash
./teardown.sh
```

Your `work/` files stay.
