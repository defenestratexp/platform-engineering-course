# l05 challenge: a counter that never loses a write, and a watcher that resumes

**Type:** build to a contract. **Time:** 45-75 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), `kubectl`, `jq`, `bash`. Everything lives in namespace
`m05-l05`.

## The ticket

> **PLAT-482** · Priority: medium
>
> Our release tooling keeps a deploy counter in ConfigMap `counter` (key `count`). Several
> pipelines bump it at the same time, and the number keeps coming out low. The script they
> all use is `work/bump.sh`; it looks fine when you run it by hand.
>
> We also want a small watcher for the audit log: after a pipeline restarts, it should pick
> up every change to the counter since the last version it recorded, no gaps, no repeats.
> When that version is too old for the API server to replay, it must say so clearly instead
> of hanging or pretending all is well, so the caller knows to start over.
>
> Plain `bash`, `kubectl` and `jq` only. No Go, no client libraries, no locks outside the
> cluster.

## Setup

```bash
./setup.sh
```

Creates `m05-l05` and ConfigMap `counter` with `count=0`.

## The contract

**`work/bump.sh <namespace> <configmap>`**

- Adds exactly 1 to `data.count` of the ConfigMap.
- Correct with any number of copies running at the same time: N successful calls add
  exactly N.
- Exit 0 when the increment is stored. A conflict with another writer is not an error: deal
  with it. Exit non-zero only for a real failure (the ConfigMap is missing, the cluster is
  unreachable).
- Uses the context in `DRILL_KUBE_CONTEXT`, default `k3d-practice` (the starter shows how).

**`work/watch.sh <namespace> <configmap> <resourceVersion> <n>`**

- Prints the first `n` changes to that one ConfigMap that happened **after**
  `<resourceVersion>`, oldest first, one line each: `<resourceVersion> <count>`, for
  example `1515517 42`. Changes that happened before the script started count, so it
  must replay history, not only wait for new events.
- Prints nothing else on stdout (diagnostics go to stderr), and exits 0 after the `n`th line.
- If the API server cannot serve that `resourceVersion` because it is too old (410 Gone),
  it prints a message to stderr, prints nothing on stdout, and exits **3**.

## Done when

`./verify.sh` prints PASS. It runs 8 copies of `bump.sh` at once, 5 calls each, and requires
the count to be exactly 40; then it makes changes, calls `watch.sh` with resource versions
from that history and compares the lines; then it asks for a version the server no longer
keeps.

## Rules

- Start by proving the bug: run the starter with several copies in parallel and see the
  count come out low. Write down why in `MY-NOTES.md`.
- Talk to the API with `kubectl` (`get`, `replace`, `patch`, `get --raw`), or `curl` through
  `kubectl proxy` if you prefer. The lesson's Try it section has everything you need.
- Don't edit `verify.sh`.

## Clean up

```bash
./teardown.sh
```
