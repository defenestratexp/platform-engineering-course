# f10 challenge: the quotes service is down

**Type:** break/fix. **Time:** 30-45 minutes. **Needs:** k3d cluster `practice` (`kubectl`
context `k3d-practice`). Everything lives in namespace `f10`.

## The ticket

> **OPS-1187** · Priority: high · Reporter: on-call
>
> `quotes` in namespace `f10` is down. Requests to the `quotes` Service fail. It was
> redeployed this morning with "small config cleanups". The dashboard shows the pod
> restarting. Please get it serving again.

That's all you get. The manifests in `manifests/` are what was deployed, but the method in
this lesson says to start from the running workload, so leave them closed until the cluster
has told you what it can.

## Setup

```bash
./setup.sh
```

## Done when

- Deployment `quotes` is fully rolled out and its pod is Ready.
- `GET /` through Service `quotes` returns the quote in ConfigMap `quotes-data`.
- The workload still runs as service account `quotes`, and has no more access than it needs.
- `./verify.sh` prints PASS.

## Rules

- Follow the method: define the symptom, start from the workload (`get`, `describe`, events,
  logs, including `--previous`), one hypothesis and one change at a time.
- Keep a log in `MY-NOTES.md` as you go, not afterwards: each hypothesis, the test, the result.
- Don't change the quote in `quotes-data`, and don't give the service account wildcard or
  cluster-wide access to make the problem go away.

To try the Service yourself without a port-forward:

```bash
kubectl --context k3d-practice get --raw /api/v1/namespaces/f10/services/http:quotes:http/proxy/
```

## Clean up

```bash
./teardown.sh
```
