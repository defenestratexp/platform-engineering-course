# l03 challenge: checkout drops requests on every deploy

**Type:** break/fix. **Time:** 30-50 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), `jq`. Everything lives in namespace `m05-l03`.

## The ticket

> **CHK-907** · Priority: high
>
> Every time we deploy `checkout`, the storefront logs a burst of failed calls to it:
> connection refused, mostly, for a good half-minute, and a few more right at the end.
> Separately, the pods restart a couple of times every time they start, which the on-call
> dashboard flags as a crash loop, and then they "settle". The app team says the service
> takes about 15 seconds to warm its caches before it listens, and that it shuts down
> immediately on SIGTERM, which "is what you're supposed to do". They'd like deploys to be
> invisible to callers.

## Setup

```bash
./setup.sh
```

The starting manifests are in `manifests/checkout.yaml`.

## Done when

- Deployment `checkout` runs at least 2 replicas, fully rolled out, and its containers
  don't restart on start-up.
- `./verify.sh` prints PASS. It runs a client in the namespace that calls Service
  `checkout` ten times a second, triggers `kubectl rollout restart deploy/checkout`, waits
  for every old pod to be gone, and requires **zero** failed requests and no restarts.
  It takes one to three minutes.

## Rules

- No AI assistance. `kubectl explain pod.spec.containers.lifecycle`, `kubectl explain
  pod.spec.containers.startupProbe`, the lesson, and the cluster's events.
- Don't change the app's behaviour: the 15-second warm-up and the immediate exit on
  SIGTERM stay as they are. Fix how Kubernetes runs it.
- Keep a liveness probe: if the app hangs after it has started, it must still be restarted.
- Make one change at a time and run `./verify.sh` after each. Write down which failures
  each change removed.

## Clean up

```bash
./teardown.sh
```
