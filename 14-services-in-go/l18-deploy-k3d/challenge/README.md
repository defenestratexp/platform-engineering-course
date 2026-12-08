# l18 challenge: notebin on Kubernetes

**Type:** build to a contract. **Time:** about 2.5 hours. **Needs:** Docker, k3d with the
`practice` cluster running, kubectl, Python 3, Go 1.25+, openssl.

The image from l16 runs on one machine. Now run notebin on the cluster the way you would want
a team to run it in production: two replicas, nothing secret in the spec, nothing running as
root.

## The task

Write Kubernetes manifests in **`work/deploy/`** and apply them to namespace **`m14-l18`**
(setup creates it; don't put a namespace in the manifests, apply with `-n`).

**Deployment `notebin`**

- **2 or more replicas**, all Ready.
- The image is one you built from `work/` and imported into the cluster. Name it
  `course-m14-notebin:<tag>` (so teardown can find it) and pin a real tag, or a digest:
  never `:latest`, never untagged.
- The database connection comes from a **Secret** you create with `kubectl` (not from a
  manifest), read with `secretKeyRef`. The database password must not appear anywhere in the
  Deployment spec. The app takes the DSN as a flag; Kubernetes can expand `$(VAR)` in `args`.
  Inside the cluster the database is reachable as **`mysql:3306`** (setup made that Service);
  the user is `web`, the password is `../../lib-notebin/db password web`, the database
  `notebin`, and the DSN needs `parseTime=true`.
- The TLS certificate and key come from a **Secret mounted as files** (a `kubernetes.io/tls`
  Secret is the natural choice), readable by the app's non-root user. Use the certificate
  setup put in `work/assets/tls/`. Point the app at the files with `-tls-cert` and `-tls-key`.
- Security, on the container or the pod: `runAsNonRoot: true`, a numeric non-zero
  `runAsUser`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true`, capabilities
  drop `ALL`.
- CPU and memory **requests**, and a memory **limit**.

**Service `notebin`**

- Port **443**, routing to the app's HTTPS port, with both pods as endpoints.

`verify.sh` checks all of the above from the API, then runs a short-lived, locked-down curl
pod in the namespace that requests `https://notebin.m14-l18.svc.cluster.local/` and
`/note/view/1`; both must answer `200` (the second proves the pods reach the database).

## Setup

```bash
./setup.sh
```

It copies the app (as l17 left it) into `work/`, rebuilds the lab database (stage `users`),
writes a self-signed certificate to `work/assets/tls/`, creates namespace `m14-l18`, attaches
the database container to the k3d network and creates Service `m14-l18/mysql` pointing at it
(a Service without a selector plus a hand-made EndpointSlice; look at both).

Then, roughly: build an image from `work/`, `k3d image import <image> -c practice`, create
the two Secrets, write and apply the manifests, and watch the rollout. When something isn't
Ready, `kubectl -n m14-l18 describe pod` and `kubectl -n m14-l18 logs` are where the answer
is.

Creating the DSN Secret without putting the password on your command line is part of the
exercise. Every time you change the code, build a **new tag**: reusing a tag changes nothing
the Deployment can see.

## Done when

```bash
./verify.sh
```

And you can explain how the private key gets from your disk to a file the app can read, and
who else can read it at each step.

## Rules

- **No AI assistance.** `kubectl explain` (`kubectl explain deployment.spec.template.spec.securityContext`)
  and the Kubernetes docs are your references.
- No secret values in `work/deploy/` or anywhere else in `work/` that git would track.
- Don't edit `verify.sh`, the starter, or anything outside `work/`.
- Keep `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```

Deletes namespace `m14-l18`, removes the lab database container and every `course-m14-*`
image from Docker and from the k3d nodes. `work/` is kept.
