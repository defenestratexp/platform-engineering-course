# l18 Run it on Kubernetes

By the end you can deploy a containerised Go service to a Kubernetes cluster as a workload
someone else would sign off: several replicas, configuration and credentials from Secrets
(never from the spec or the image), TLS material mounted as files a non-root process can
read, a locked-down security context, resource requests and limits, and a Service in front.
You can also get a locally built image into a k3d cluster without a registry, and point
pods at a database that lives outside the cluster.

## Why it matters on a platform team

Most production incidents in a cluster trace back to the Deployment spec: a pod with no
memory limit that takes a node down, a password readable by anyone with `get deployment`,
an image tag that changed under a rollout, a container that runs as root because nobody
said otherwise. Clusters enforce some of this with admission policy (Pod Security Admission's
`restricted` profile, Kyverno, Gatekeeper), and platform teams write those policies. You need
to know what each field does to write a spec that passes, and to explain the policy to a team
whose spec doesn't.

## Concepts

### Getting an image to the nodes

The kubelet on each node asks the node's container runtime (containerd, in k3s) to pull the
image named in the pod spec. Normally that's a pull from a registry. On a local k3d cluster
you can skip the registry: `k3d image import` copies an image from your Docker daemon into
every node's containerd store.

```bash
docker build -t demo-api:3f9c2e1 .
k3d image import demo-api:3f9c2e1 -c practice
```

Whether the kubelet then tries to pull anyway depends on `imagePullPolicy`. When it isn't
set, it defaults to `Always` for an image tagged `:latest` (or untagged, which means
`latest`) and `IfNotPresent` for any other tag. So a `:latest` image you imported will still
be pulled from Docker Hub, fail, and leave the pod in `ErrImagePull`. Use a real tag. A
unique tag per build (a commit SHA, a timestamp) also makes every change a new pod template,
so `kubectl apply` actually rolls the pods; re-importing the same tag changes nothing the
Deployment can see.

### Secrets, and getting them into the process

A **Secret** is a namespaced object holding small pieces of data (base64-encoded in the API,
which is an encoding, not encryption). Create them out of band, from files or stdin, so the
value never sits in a manifest in git:

```bash
kubectl -n demo create secret generic api-db --from-file=url=./db-url.txt
kubectl -n demo create secret tls api-tls --cert=server.crt --key=server.key
```

`--from-literal=password=...` works too, but it puts the value on your command line, in your
shell history and in the process list. A `kubernetes.io/tls` Secret always has the keys
`tls.crt` and `tls.key`.

A container gets Secret data two ways:

**As environment variables**, via `secretKeyRef`:

```yaml
env:
  - name: DB_URL
    valueFrom:
      secretKeyRef:
        name: api-db
        key: url
```

Kubernetes expands `$(NAME)` references to the container's own env vars in `command` and
`args`, so an app that only takes flags can still receive the value without it appearing in
the spec:

```yaml
args: ["-db=$(DB_URL)", "-port=8443"]
```

The spec stores the literal text `$(DB_URL)`; the value exists only in the running process.
(Anyone who can `kubectl exec` into the pod, or read `/proc` on the node, can still see it.
Secrets limit who can read the value through the API; they aren't a vault.)

**As files**, by mounting a `secret` volume. Each key becomes a file:

```yaml
volumes:
  - name: certs
    secret:
      secretName: api-tls
      defaultMode: 0440
containers:
  - volumeMounts:
      - name: certs
        mountPath: /etc/api/tls
        readOnly: true
```

Files are better for anything large or anything the app re-reads (certificates that rotate:
the kubelet updates mounted Secret files in place; env vars never change after start).

### Making mounted files readable by a non-root user

Secret files are owned by root. A process running as UID 65532 can read them only through
the "other" or "group" permission bits. Two fields work together:

- `defaultMode` sets the files' permission bits (`0440`: owner and group may read).
- `fsGroup` in the **pod** security context sets the group that owns volume files, and adds
  that group to the container's process.

With `fsGroup: 65532` and `defaultMode: 0440`, the app's group can read the key and nobody
else can. `defaultMode: 0444` also works, and is the lazy answer: every user in the container
can read the private key.

### The security context

Two levels: `spec.template.spec.securityContext` (the pod: applies to every container and to
volumes) and `containers[].securityContext` (one container; overrides the pod for the fields
both have).

| Field | Effect |
|---|---|
| `runAsNonRoot: true` | the kubelet refuses to start the container if it would run as UID 0 |
| `runAsUser: 65532` | the UID to run as, overriding the image's `USER` |
| `runAsGroup`, `fsGroup` | primary group of the process; group that owns volumes |
| `allowPrivilegeEscalation: false` | sets `no_new_privs`: setuid binaries can't raise privileges |
| `readOnlyRootFilesystem: true` | the container's filesystem is read-only; mount an `emptyDir` where it genuinely writes |
| `capabilities: {drop: ["ALL"]}` | removes all Linux capabilities, even the default ones |
| `seccompProfile: {type: RuntimeDefault}` | filters system calls with the runtime's default profile |

These are exactly the fields Pod Security Admission's `restricted` level requires. A Go
binary that listens on a port above 1024 and writes only to stdout needs none of the things
they take away.

### Resources: requests and limits

`requests` are what the scheduler reserves on a node for the container; `limits` are the
ceiling the kernel enforces.

```yaml
resources:
  requests: {cpu: 100m, memory: 96Mi}
  limits: {memory: 192Mi}
```

Over its **memory** limit, the container is killed (`OOMKilled`, exit code 137) and
restarted. Over its **CPU** limit, it's throttled, which can quietly turn a 20 ms request
into 200 ms. Many teams set a memory limit and no CPU limit for that reason. A container
with no requests at all is scheduled as if it costs nothing, and is the first evicted under
pressure.

### Services, names and ports

A Service gives a stable virtual IP and DNS name (`<service>.<namespace>.svc.cluster.local`)
to the set of pods its `selector` matches. `port` is what clients connect to; `targetPort` is
the container's port, by number or by the **name** you gave it in `ports:`. Naming ports lets
you move the container port without touching the Service.

A Service can also point **outside** the cluster. Leave out the selector and create the
endpoints yourself, as an EndpointSlice labelled with the Service's name:

```yaml
apiVersion: v1
kind: Service
metadata: {name: ledger-db}
spec:
  ports: [{name: pg, port: 5432}]
---
apiVersion: discovery.k8s.io/v1
kind: EndpointSlice
metadata:
  name: ledger-db-1
  labels: {kubernetes.io/service-name: ledger-db}
addressType: IPv4
ports: [{name: pg, port: 5432}]
endpoints: [{addresses: ["192.0.2.10"]}]
```

Pods now reach `ledger-db:5432`, and moving the database means changing one object, not
every app's configuration. The challenge's setup does this for the lab database, so your
pods use `mysql:3306`.

### Replicas need shared state

Two replicas behind one Service means consecutive requests from one browser land on
different pods. That works for notebin only because sessions live in MySQL (l09); an
in-memory session store would log users out at random. Anything a replica keeps in memory
between requests is a bug once there are two of them.

## Try it

In your `practice` cluster, with any small HTTP image you have locally (or build the l16
`imgdemo` example into a server):

```bash
kubectl create namespace scratch
kubectl -n scratch create secret generic demo --from-literal=greeting=hello
kubectl -n scratch run probe --image=busybox:1.36 --restart=Never \
    --overrides='{"spec":{"containers":[{"name":"probe","image":"busybox:1.36",
      "command":["sh","-c","echo greeting=$(GREETING); id; sleep 3600"],
      "env":[{"name":"GREETING","valueFrom":{"secretKeyRef":{"name":"demo","key":"greeting"}}}],
      "securityContext":{"runAsUser":1000,"runAsNonRoot":true}}]}}'
kubectl -n scratch logs probe                         # greeting=hello, uid=1000
kubectl -n scratch get pod probe -o yaml | grep -n -A3 GREETING   # no value in the spec
```

Now try a pod with `runAsNonRoot: true` and no `runAsUser`, using an image whose user is
root (plain `busybox`), and read the event: `kubectl -n scratch describe pod <name>`. Clean up
with `kubectl delete namespace scratch`.

## Common mistakes

- **`ErrImagePull` / `ImagePullBackOff` for an image you imported**: it's tagged `latest`
  (so the policy is `Always`), or imported into a different cluster (`-c`), or the tag in the
  manifest doesn't match.
- **`CreateContainerConfigError: secret "x" not found`**: the Secret is in another namespace,
  or misspelled. Secrets are namespaced.
- **`container has runAsNonRoot and image will run as root`**: the image's user is root and
  the spec doesn't set `runAsUser`.
- **`open /tls/tls.key: permission denied`** in the app's log: the mounted key isn't readable
  by the app's UID or group. Look at `fsGroup` and `defaultMode`.
- **`read-only file system`**: the app writes somewhere (a temp file, a cache). Mount an
  `emptyDir` at that path.
- **`OOMKilled` in `kubectl describe pod`, restart count climbing**: the memory limit is below
  what the process needs.
- **Pods Ready, Service returns nothing**: the Service selector doesn't match the pod
  labels. `kubectl get endpointslices -l kubernetes.io/service-name=<svc>` shows no
  addresses.
- **`apply` changed nothing after a rebuild**: same tag, so same pod template. Use a new tag.

## AWS ↔ GCP

- **Images:** EKS nodes pull from ECR with the node's IAM role; GKE nodes pull from Artifact
  Registry with the node service account. No pull secrets for the cloud's own registry.
- **Secrets:** both clusters can encrypt Secrets at rest with a cloud KMS key. Many teams
  keep the source of truth in AWS Secrets Manager or Google Secret Manager and sync it in with
  the External Secrets Operator or the Secrets Store CSI driver, so nobody runs
  `kubectl create secret` by hand.
- **Databases:** RDS or Cloud SQL replace the lab container. With Cloud SQL, the Cloud SQL
  Auth Proxy sidecar is common; RDS is reached directly over the VPC. A selectorless Service
  or `ExternalName` Service gives either a stable in-cluster name.
- **Policy:** the security-context fields are the same everywhere; GKE Autopilot enforces a
  baseline itself, EKS leaves it to Pod Security Admission or your policy engine.

## Check yourself

1. You import `api:latest` into k3d and the pod sits in `ImagePullBackOff`. Why, and what
   two fixes are there?
2. Why is `args: ["-dsn=$(DB_DSN)"]` with `DB_DSN` from a `secretKeyRef` better than writing
   the DSN into `args`? What does it not protect against?
3. A non-root app can't read its mounted TLS key. Which two fields do you look at, and which
   combination keeps the key readable by the app and nobody else?
4. What's the difference between hitting the memory limit and hitting the CPU limit?
5. Your Service has no endpoints although both pods are Ready. What's the first thing you
   compare?
6. Why would two replicas break an app that keeps sessions in memory?

<details>
<summary>Answers</summary>

1. With the `latest` tag (or no tag) the pull policy defaults to `Always`, so the kubelet
   tries a registry that doesn't have it. Use a specific tag (then it's `IfNotPresent`), or set
   `imagePullPolicy: IfNotPresent` explicitly. A specific tag is better.
2. The value isn't stored in the Deployment, so anyone who can read Deployments, CI logs of
   `kubectl get -o yaml`, or the manifests in git doesn't see it. It doesn't protect against
   someone who can read the Secret, `exec` into the pod, or inspect the process on the node.
3. `fsGroup` (pod security context) and the volume's `defaultMode`. Set `fsGroup` to the
   app's group and `defaultMode: 0440`: root owns the file, the app's group can read it, other
   users can't.
4. Memory over the limit: the kernel kills the container (`OOMKilled`) and it restarts. CPU
   over the limit: it's throttled, never killed, and just gets slower.
5. The Service's `selector` against the pods' labels (`kubectl get pods --show-labels`).
6. Each pod has its own memory. A login stored on pod A is unknown to pod B, so a user whose
   next request is load-balanced to B appears logged out.

</details>

## Further reading

- *Let's Go* (Alex Edwards): ch. 8 (sessions in a shared store) is what makes replicas work;
  deployment is beyond the book.
- Kubernetes docs: [Secrets](https://kubernetes.io/docs/concepts/configuration/secret/),
  [Define dependent environment variables](https://kubernetes.io/docs/tasks/inject-data-application/define-interdependent-environment-variables/)
  (the `$(VAR)` syntax),
  [Configure a Security Context](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/),
  [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/),
  [Resource management for pods and containers](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/),
  [Images: pull policy](https://kubernetes.io/docs/concepts/containers/images/#image-pull-policy),
  [Services without selectors](https://kubernetes.io/docs/concepts/services-networking/service/#services-without-selectors).
- k3d: [`k3d image import`](https://k3d.io/stable/usage/commands/k3d_image_import/).
- This course: [05 Kubernetes core](../../05-kubernetes-core/) and
  [07 Kubernetes in production](../../07-kubernetes-production/) for the same objects in
  depth.
