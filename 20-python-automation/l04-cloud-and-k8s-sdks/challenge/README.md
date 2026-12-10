# l04 challenge: an owner label on everything

**Type:** build to a contract. **Time:** 2-3 hours. **Needs:** Python 3.12+, k3d cluster
`practice` (`kubectl` context `k3d-practice`), network access the first time (`setup.sh`
installs the pinned `kubernetes`, `google-cloud-storage` and `PyYAML` clients from
`requirements.txt` into `.venv/`, about 200 MB). Namespaces `m20-l04` and `m20-l04-other`.
The fake Cloud Storage API listens on `127.0.0.1:18340` (set `M20_L04_PORT` before
`setup.sh` to change it). **No cloud account is used.**

## The ticket

> **FINOPS-77** · Priority: medium
>
> Cost allocation needs an `owner` label on every workload and every bucket. A spreadsheet
> maps each app to its team (`owners.yaml`). Write one tool, `labeler`, that adds the missing
> labels: report by default, change only with `--apply`. It must be safe to run from a
> CronJob every hour (no churn when nothing is missing), must never overwrite an owner someone
> already set, and for Kubernetes it should be able to keep watching for a while, so new
> Deployments get labelled within seconds.

## Setup

```bash
./setup.sh
.venv/bin/python work/labeler.py k8s --context k3d-practice --namespace m20-l04 --owners work/owners.yaml
STORAGE_EMULATOR_HOST=http://127.0.0.1:18340 \
    .venv/bin/python work/labeler.py gcs --project demo-project --owners work/owners.yaml
./teardown.sh     # when you're done: namespaces, fake API
```

`work/labeler.py` has the command line; the two backends are yours. `fakegcs.py` is a small
stand-in for the Cloud Storage JSON API: with `STORAGE_EMULATOR_HOST` set, the real
`google-cloud-storage` client talks to it with anonymous credentials. Its docstring lists what
it implements and its admin endpoints (`/_admin/reset`, `/_admin/log`, `/_admin/state`).

## The contract

```
labeler.py k8s --namespace NS --owners FILE [--context CTX] [--selector SELECTOR] [--apply] [--watch SECONDS]
labeler.py gcs --project PROJECT --owners FILE [--apply]
```

**Owners file.** A YAML mapping of app name to team name, both strings. Anything else (not a
mapping, a non-string value, invalid YAML) is an error: exit `3`, before any API call.

**Targets.** `k8s`: the Deployments in `--namespace` (only that namespace) matching
`--selector` (a Kubernetes label selector; all Deployments when omitted), using the kubeconfig
context `--context` (the current context when omitted). A Deployment's app name is its
`app.kubernetes.io/name` label. `gcs`: every bucket in `--project`; a bucket's app name is its
`app` label. Use the official clients (`kubernetes`, `google-cloud-storage`); list through
their paging, so a namespace or project of any size is covered.

**Labelling.** A target that has an `owner` label (any value) is left alone: never written to.
A target without one whose app name is in the owners file gets `owner=TEAM`; it is
**labelled**. Any other target is **unknown**.

- Without `--apply`, nothing is written: the tool only reports.
- With `--apply`, each labelled target gets exactly one change: the `owner` label is added and
  every other label and field is left as it was. A Deployment that needs nothing is not written
  to (its `resourceVersion` doesn't change), so a second run changes nothing.
- `gcs --apply`: each bucket PATCH carries the precondition `ifMetagenerationMatch` (the
  metageneration you read), so it can't overwrite a concurrent change, and a transient error
  (`503`) on one bucket doesn't fail the run. Read the client library's retry docs: you may
  not need to write a retry loop.
- `k8s --watch SECONDS`: after the first pass, keep watching the same Deployments for that many
  seconds and treat every Deployment that appears or changes the same way (so a Deployment
  created during the window, or one whose `owner` label someone removes, is labelled within a
  few seconds). Start the watch where the list left off, so nothing is missed. Then exit.

**Output.** stdout gets exactly one JSON object when the run ends:

```json
{"labelled": ["checkout", "search-api"], "unknown": ["legacy-cron"], "applied": true}
```

`labelled`: names labelled during this run (with `--apply`) or that would be (without).
`unknown`: names that are unknown at the end of the run. Both sorted. `applied`: whether
`--apply` was given. Logs go to stderr.

**Exit codes.** `0`: nothing is unknown and every change succeeded. `1`: something is unknown,
or a change or API call failed. `2`: usage. `3`: invalid owners file.

## Done when

```bash
./verify.sh       # exit 0 = PASS (about 30 seconds)
```

`verify.sh` resets the fixture Deployments, runs a report, an apply, a second apply and another
selector, then a 12-second `--watch` during which it creates two Deployments and removes
`web`'s owner label. It compares labels and `resourceVersion`s before and after every run, in
both namespaces. Then it resets the fake Cloud Storage API and runs a report, an apply and a
second apply, reading the API's request log (one bucket's first PATCH fails with `503`).

## Optional ☁ extension (ungraded)

If you have a GCP project you may use, create two throwaway buckets with an `app` label
(`gcloud storage buckets create gs://NAME --project P --update-labels=app=checkout`), run
`labeler.py gcs --project P --owners ...` without `STORAGE_EMULATOR_HOST`, and see Application
Default Credentials at work (`gcloud auth application-default login`). Delete the buckets
afterwards. Nothing in the graded challenge needs this.

## Rules

- No AI assistance. `.venv/bin/python -m pydoc kubernetes.client.AppsV1Api`,
  `pydoc kubernetes.watch.Watch`, `pydoc google.cloud.storage.Bucket.patch`, the
  [l04 tutorial](../README.md) and the official client docs are your references.
- Use the pinned packages in `.venv/` and the standard library.
- Don't edit `verify.sh`, `fakegcs.py`, `manifests/` or `starter/`.
- In `MY-NOTES.md`, explain why the PATCH precondition makes the client library willing to
  retry, and what would happen to a concurrent label change without it.
- Run `./teardown.sh` when you're done.
