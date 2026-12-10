# l01 challenge: the release nobody can deploy

**Type:** break/fix. **Time:** 30-45 minutes. **Needs:** k3d cluster `practice` (`kubectl`
context `k3d-practice`), Helm 3.14+ or 4.x, `jq`. Everything lives in namespace `m23-l01`,
release `ledger`. If Helm is missing, `setup.sh` and `verify.sh` exit 2 (not runnable).

## The ticket

> **LEDG-77** · Priority: high
>
> Every deploy of `ledger` since yesterday fails. Yesterday's 1.1 rollout failed, someone
> re-ran it with a longer timeout, and the CI runner was recycled half-way through. Now the
> pipeline doesn't even get as far as the cluster:
>
> ```
> Error: UPGRADE FAILED: another operation (install/upgrade/rollback) is in progress
> ```
>
> We need 1.1 out today. Production runs **three** replicas. The pipeline runs, from this
> directory:
>
> ```bash
> helm upgrade ledger ./chart/ledger -n m23-l01 -f deploy/values-1.1.yaml --wait --timeout 120s
> ```
>
> Don't uninstall the release: audit wants the deploy history kept.

## Setup

```bash
./setup.sh
```

It installs `ledger` and replays the deploy history (about a minute): the 1.0 install, the
failed 1.1 upgrade, and the retry whose runner was killed.

## Done when

`./verify.sh` prints PASS. It runs the pipeline's command above itself, then checks that
the release is `deployed`, that revisions 1 and 2 are still in its history, that the
Deployment has three Ready replicas, and that every pod serves `ledger 1.1`.

## Rules

- No AI assistance. `helm history`, `helm status`, `helm get`, `kubectl describe` and the
  Helm docs are what you need.
- Change only `chart/` and `deploy/`, and the release through `helm`. Don't uninstall it,
  and don't `kubectl edit` or `kubectl scale` the Deployment: the next pipeline run would
  undo it.
- Find out why revision 2 failed before you change anything. Write it down in
  `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```
