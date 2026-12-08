# l19 challenge: alive, ready, and leaving politely

**Type:** build to a contract. **Time:** about 2 hours. **Needs:** Docker, k3d with the
`practice` cluster running, kubectl, Python 3, Go 1.25+, curl.

notebin runs on the cluster (l18), but Kubernetes can't tell a pod that is starting, a pod
whose database is gone, and a pod that is stuck from one that is fine. And on every rollout
it kills pods in the middle of requests. Fix both.

## The task

The starter is the app and manifests as l18 left them, already **running** in namespace
**`m14-l19`** as image `course-m14-notebin:l19-start` (setup built and deployed it).

**In the app (`work/`):**

- **`GET /ping`** (liveness): `200` whenever the process can serve HTTP. It must **not**
  touch the database.
- **`GET /readyz`** (readiness): `200` when a database ping succeeds, **`503`** when it
  doesn't. Bound the ping with a short timeout from the request's context: with the database
  not answering at all, `/readyz` must still respond within about 3 seconds.
- Both sit **outside** the session and CSRF middleware (no session cookie on a probe), and
  aren't logged at INFO on every call.
- **Graceful shutdown:** on `SIGTERM`, stop accepting connections, let in-flight requests
  finish (with a bound shorter than the pod's grace period), close the database pool, and
  **exit `0`**.

**In the cluster (`work/deploy/`, namespace `m14-l19`):**

- A **liveness probe** on `/ping` and a **readiness probe** on `/readyz`, both `httpGet` with
  `scheme: HTTPS`, each with an explicit **`timeoutSeconds` of 2 or more**.
- Build a **new** image tag from your code (name it `course-m14-notebin:<tag>`),
  `k3d image import` it into `practice`, update the image in `work/deploy/deployment.yaml`,
  and apply. The Secrets setup created (`notebin-db`, `notebin-tls`) are already there.
- 2 replicas Ready, and **no container restarts** in the namespace. If something made pods
  restart while you worked, fix the cause and roll the pods again
  (`kubectl -n m14-l19 rollout restart deploy/notebin`) so the count starts from zero.

`verify.sh` checks, in order:

| Where | Check |
|---|---|
| local | builds `work/`, runs it with HTTPS on `:4471`; `/ping` and `/readyz` are `200`; `/readyz` sets no cookie |
| local | freezes the lab database (`docker pause`; unpaused right after): `/readyz` is `503` within 4 seconds, `/ping` is still `200` |
| local | sends `SIGTERM`: the process exits within 25 seconds, with status `0` |
| cluster | both probes on the paths above, `HTTPS`, `timeoutSeconds` 2 or more |
| cluster | the rollout is complete, 2 replicas Ready, not still the `l19-start` image, zero restarts |
| cluster | a curl pod in the namespace gets `200` from `/ping` and `/readyz` through Service `notebin` |

## Setup

```bash
./setup.sh
kubectl -n m14-l19 get pods,svc,endpointslices
```

Setup rebuilds the lab database (stage `users`), writes a certificate to `work/assets/tls/`,
creates the namespace and its `mysql` Service, builds and imports the starter image, creates
the two Secrets, applies `work/deploy/` and waits for the rollout. Before you change
anything, try a rollout of the starter (`kubectl -n m14-l19 rollout restart deploy/notebin`)
while a loop of `curl` runs against it, and note what you see.

## Done when

```bash
./verify.sh
```

And you've done this check by hand, which `verify.sh` can't do for you: break the database
for the pods (for example, put a wrong password in the `notebin-db` Secret and roll the
pods, or `docker pause course-m14-mysql` for a minute) and watch the pods go NotReady and
drop out of the Service **without restarting**. Write down what `kubectl get pods`,
`kubectl get endpointslices` and `kubectl describe pod` showed. Put things back afterwards.

## Rules

- **No AI assistance.** The Kubernetes probe docs, `go doc net/http.Server.Shutdown` and
  `go doc os/signal.NotifyContext` are your references.
- Don't edit `verify.sh`, the starter, or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```

Deletes namespace `m14-l19`, removes the lab database container and every `course-m14-*`
image from Docker and from the k3d nodes. `work/` is kept.
