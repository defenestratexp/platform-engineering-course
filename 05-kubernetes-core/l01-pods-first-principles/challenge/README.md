# l01 challenge: the report service and its log shipper

**Type:** build to a contract. **Time:** 25-45 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), `jq`. Everything lives in namespace `m05-l01`.

## The ask

> **PLAT-482** · onboarding
>
> The reporting team is moving `report` onto the cluster. On their VM it was three scripts
> run by hand in a fixed order. They sent us the scripts and the rules; we need the
> Kubernetes objects. Last time someone packed all three into `containers:` the app
> crash-looped on every deploy and the shipper lost the first minute of logs.

The three scripts are below, exactly as the team wrote them. Use them as they are (the
`command`/`args` of each container); the job is the Pod's structure, not the scripts.

**`seed`** prepares the schema file the app serves, then exits:

```sh
echo "schema=v3" > /work/schema
```

**`shipper`** forwards the app's log file to its own standard output for as long as the app
runs. It takes a few seconds to "connect to the log backend" before it is ready, and it marks
readiness by creating `/logs/.ready`:

```sh
sleep 5
touch /logs/.ready
exec tail -n +1 -F /logs/app.log
```

**`app`** refuses to start unless the shipper is ready, serves the schema on port 8080, and
writes a heartbeat line to its log file every two seconds:

```sh
test -f /logs/.ready || { echo "log shipper is not ready; refusing to start" >&2; exit 1; }
mkdir -p /www && cp /work/schema /www/index.html
httpd -p 8080 -h /www
while true; do echo "$(date -u +%H:%M:%S) report heartbeat" >> /logs/app.log; sleep 2; done
```

All three run in `busybox:1.36.1` (run each with `sh -c`).

## The contract

In namespace `m05-l01`:

1. A Deployment named `report` with 1 replica. Its Pods are labelled `app: report`.
2. In each Pod:
   - `seed` runs to completion **before anything else starts**.
   - `shipper` starts after `seed` has finished, **keeps running for the life of the Pod**,
     and is restarted if it ever exits. It is a helper, not the app: it must not be listed
     among the Pod's regular containers.
   - `app` starts only **after `shipper` is ready** (has created `/logs/.ready`), and never
     restarts because the shipper wasn't ready.
   - `app` and `shipper` see the same `/logs` directory; `seed` and `app` see the same
     `/work` directory.
3. A Service named `report`, port `80`, that sends traffic to the `app` container's
   port 8080.

## Setup

```bash
./setup.sh      # creates the empty namespace m05-l01
```

Write your manifests anywhere under `challenge/work/` and apply them.

## Done when

`./verify.sh` prints PASS. It checks, from the outside:

- the Deployment is rolled out and the Service returns `schema=v3`;
- start order, from the containers' own start and finish timestamps;
- `shipper` is a running init-phase container, and `app` has never restarted;
- the shipper's output contains the app's heartbeat lines;
- all of the above again on a fresh Pod (verify deletes the Pod once).

## Rules

- No AI assistance. Use `kubectl explain pod.spec.initContainers`, the docs linked from the
  lesson, and what the cluster tells you.
- Don't change the scripts' behaviour to dodge the ordering (no "wait until ready" loop in
  `app`). Make Kubernetes do the ordering.
- Write in `MY-NOTES.md` why your first attempt did or didn't work, from timestamps.

## Clean up

```bash
./teardown.sh
```
