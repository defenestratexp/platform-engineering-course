# l04 challenge: the namespace that went restricted

**Type:** break/fix. **Time:** 60-90 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`) with NetworkPolicy enforcement (k3s enforces it by
default). Namespaces `m11-l04` (the case portal) and `m11-l04-edge` (the edge, owned by
the networking team: don't change it).

## The ticket

> **PLAT-2405** · Priority: high
>
> As part of the IL4 hardening baseline, the platform labelled `m11-l04` with Pod Security
> `restricted` (enforce, warn and audit) this morning. Since then none of the case portal's
> four workloads can start. Rolling the label back is not an option: it is the control the
> assessor will test.
>
> While you're in there, close the other two findings from the same review: pods that
> carry a Kubernetes API token they never use, and a namespace where every pod can talk to
> everything. The flows below are all the portal needs.

## Setup

```bash
./setup.sh
```

It creates both namespaces, the platform's ConfigMaps and the syncer's ServiceAccount and
Role, then applies the portal's manifests from `work/` exactly as they were before the
baseline. Edit the files in `work/` and `kubectl apply -f work/`.

## What's running

| Workload | Image | What it does | Reached on |
|---|---|---|---|
| `frontend` | `busybox:1.36.1` | serves the portal page (ConfigMap `frontend-site`) | Service `frontend` port 80 → container 8080 |
| `api` | `busybox:1.36.1` | serves `/status.json` (ConfigMap `api-content`); appends its access log to `/var/log/api/access.log` | Service `api` port 8080 → container 8080 |
| `worker` | `busybox:1.36.1` | polls the api every 5s; keeps the last answer and a heartbeat in `/var/lib/worker/` | nothing |
| `syncer` | `curlimages/curl:8.11.1` | reads ConfigMap `feature-flags` through the Kubernetes API every 5s (ServiceAccount `syncer`) into `/tmp/flags.json` | nothing |

In `m11-l04-edge`, `edge` (label `app=edge`) stands in for the ingress gateway, and
`outside` is a service nothing in the portal should be able to reach.

## The contract

1. The namespace keeps `pod-security.kubernetes.io/enforce=restricted`. All four
   Deployments run with a ready pod.
2. Every container: **read-only root filesystem**; not running as UID 0. Writable paths only
   where the app writes, and the app keeps writing there (the api's access log, the
   worker's state, the syncer's copy).
3. Only the `syncer` has a ServiceAccount token. `frontend`, `api` and `worker` have none
   mounted.
4. Network: deny everything in `m11-l04`, in and out, then allow exactly:

   | From | To | Port |
   |---|---|---|
   | pods labelled `app=edge` in `m11-l04-edge` | `frontend` | its container port |
   | `worker` | `api` | TCP 8080 |
   | `syncer` | the Kubernetes API server | whatever it really listens on |
   | every pod in `m11-l04` | the cluster DNS (`kube-system`, `k8s-app=kube-dns`) | UDP and TCP 53 |

   Everything else fails, including traffic from any other pod in `m11-l04-edge`, between
   the other portal workloads, from the portal to `outside`, and to and from a brand-new
   pod in `m11-l04`.

## Done when

`./verify.sh` prints PASS. It checks the namespace label and readiness, then from inside
each pod: a write to `/` fails, the UID, and whether a token is mounted. It checks the
portal works (the edge loads the page, the worker gets fresh answers, the api writes its
log, the syncer picks up a ConfigMap change within 40 seconds), and it tries every
forbidden flow, including from two test pods it creates. It never reads your manifests.

## Rules

- No AI assistance. `kubectl explain pod.spec.securityContext`, `kubectl explain
  pod.spec.containers.securityContext`, `kubectl get events`, `kubectl logs` and the
  Pod Security Standards page are what you need.
- Don't change the namespace's labels, the images, the commands, or anything in
  `m11-l04-edge`. Don't run the syncer as a different ServiceAccount or widen its Role.
- One change at a time. When a pod won't start, read why before changing anything.

## Clean up

```bash
./teardown.sh
```

It deletes both namespaces. Your `work/` stays.
