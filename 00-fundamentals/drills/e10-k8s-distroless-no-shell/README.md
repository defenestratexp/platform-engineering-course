# Kubernetes: the pricing pod is never Ready, and there's no way in

**Budget:** ~30m  ·  **Needs:** k3d `practice` cluster, kubectl, Docker
**Module:** [00 Fundamentals](../../README.md)  ·  **Lesson:** [f04](../../f04-containers/)  ·  **Index:** [drills](../README.md)

## Symptom

From the checkout team, 15:05:

> We moved pricing-svc to the hardened base image (distroless) this morning and it has
> been 0/1 Ready ever since. The log says "started", nothing else. `kubectl exec` says
> there's no shell, so we can't look inside. Everything else in the manifest is the same
> as before the image change. Security won't let us go back to the old image.

**Requirements:** pricing is Ready and answers through its Service, configured the way
the team configured it: prices in EUR for region eu-west-1. It stays on the distroless
image.

## Setup

```bash
./setup.sh
```

Runs on the k3d `practice` cluster, in namespace `drill-e10`. The manifests are in
`manifests/`. The image is built locally by `setup.sh`; treat it as a vendor image you
can't change. The nodes are the containers `k3d-practice-server-0` and
`k3d-practice-agent-0` (`docker exec -it <node> sh`).

## Your job

Look inside the running container **without a shell in it**, find what's wrong, fix the
manifest, then:

```bash
./verify.sh
```

Note in `MY-NOTES.md` how you got in (ephemeral container, the node's namespaces, or both)
and what you saw there: the sockets the process holds and the files it can see.

## Rules

- **No AI assistance.**
- Narrate out loud. These are scored on reasoning.

## Done when

`verify.sh` prints PASS **and** you can name two ways to see a shell-less pod's listening
sockets, and say what `--target` adds to `kubectl debug`.

## Cleanup

```bash
./teardown.sh
```
