# l02 challenge: the inventory controller

**Type:** build to a contract. **Time:** 2-3 hours. **Needs:** Go 1.25+, k3d cluster
`practice` (context `k3d-practice`), `kubectl`, `jq`. Everything lives in namespace
`m13-l02`.

## The ticket

> **PLAT-640** · Priority: medium
>
> The on-call dashboard reads ConfigMap `inventory` to show which services run which
> images at what scale. Today a cron job rewrites it every five minutes with `kubectl get
> | jq | kubectl apply`, so it's up to five minutes stale, it lists services that were
> deleted (the job only adds), and when the job's pod was evicted last month the inventory
> was frozen for two days before anyone noticed.
>
> Replace the cron job with a controller. Teams opt a Deployment in with the label
> `inventory.course.example.dev/track=true`. Keep it light: the API server team will
> reject anything that polls.

## Setup

```bash
./setup.sh      # namespace m13-l02 with three Deployments and a stale inventory,
                # and starter/ copied to work/ (git-ignored)
cd work
go run . --namespace m13-l02     # runs until Ctrl-C
```

The Deployments' Pods stay Pending on purpose (their `nodeSelector` matches no node): the
controller only reads Deployment specs. `work/` is a Go module, `example.com/inventory`.
`main.go` (done) parses flags, builds a clientset and handles signals; you write `run` in
`controller.go`, and anything else you want in new files. `vendor/` holds client-go, so
the build is offline.

## Contract

The doc comment on `run` is authoritative. In short:

- ConfigMap **`inventory`** in the namespace, labelled
  `app.kubernetes.io/managed-by=inventory-controller`, has **exactly** one key per
  Deployment labelled `inventory.course.example.dev/track=true`, and no other keys:
  - key: the Deployment's name;
  - value: `spec.replicas` (1 if unset), a space, then the container images in order,
    joined with commas: `3 registry.example.com/web:1.5,registry.example.com/log-agent:0.9`.
- No tracked Deployments: the ConfigMap exists with no data. An existing `inventory`
  (like the stale one setup.sh leaves) is taken over, not refused.
- Changes to tracked Deployments, to the label, and to the ConfigMap itself (a hand edit,
  a delete) are repaired within seconds.
- Restarting the controller converges, including on Deployments deleted while it was
  down.
- When nothing changes it is **quiet**: no writes at all, and no list or get requests
  beyond the informers' own watches.
- It exits within 10 seconds of SIGTERM.

Build it from client-go's parts: a shared informer factory, listers for every read, event
handlers that only enqueue, a rate-limited work queue, and a worker that recomputes the
whole desired state. Plain client-go: no controller-runtime (that's l04).

## Done when

`./verify.sh` prints PASS. It builds `work/` offline on a temporary copy (gofmt and `go
vet` clean), resets the fixtures, and runs your controller through a **counting proxy**
(`controller -> counting proxy -> kubectl proxy -> API server`) that logs the method and
URL of every request. Then it changes Deployments (scale, image, labels, delete, create),
edits and deletes the inventory, counts requests during two quiet windows, and stops your
controller, changes the world, and starts it again. Each step has a deadline of 15-30
seconds.

## Rules

- No AI assistance. `go doc k8s.io/client-go/tools/cache`, `go doc
  k8s.io/client-go/util/workqueue`, `go doc k8s.io/client-go/informers`, the tutorial, and
  `k8s.io/sample-controller` on GitHub (read it, don't copy it) are your references.
- Before you write the queue, write a version whose handlers call the sync directly, run
  it, and scale a Deployment ten times in a loop. Note what you saw in `MY-NOTES.md`.
- Don't edit `verify.sh`, `main.go`, `deps.go` or `manifests/`.

## Clean up

```bash
./teardown.sh   # deletes m13-l02; leaves work/ alone
```
