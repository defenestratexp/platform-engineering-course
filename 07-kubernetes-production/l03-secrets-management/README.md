# l03 Secrets management

By the end you can say what a Kubernetes Secret actually protects and what it doesn't, find
every place a credential leaks on a cluster (API, etcd, nodes, environment, logs, Git), turn
on and rotate encryption at rest, choose between External Secrets Operator, the Secrets
Store CSI driver, agent injection and sealed or encrypted files, and rotate a credential
without an outage.

[05/l08](../../05-kubernetes-core/l08-config-packaging/) covered the mechanics: Secret
objects, `data` and `stringData`, env versus volume delivery, the `subPath` trap, immutable
Secrets. This lesson is about running secrets safely on a shared, audited platform.

## Why it matters on a platform team

On a multi-tenant estate the platform team usually owns the secret plumbing: the store,
the sync or mount mechanism, the identity each workload uses to fetch its credentials, and
encryption of the cluster's datastore. A credential leak is one of the most common
incidents, and almost never involves breaking encryption. It's a Secret readable by the
wrong ServiceAccount, a debug log line, a value committed to Git "because it's base64".
Auditors ask where each credential lives, who can read it, how it's rotated, and how you
know. You need answers for all four.

## Concepts

### What a Secret object actually gives you

A Secret is a ConfigMap with better handling. Base64 in `data` is an encoding for bytes,
not protection. What you do get:

| Property | What it means | What it doesn't |
|---|---|---|
| **Separate kind** | RBAC can grant ConfigMaps and withhold Secrets; audit policies can log Secret access at `Metadata` level (no bodies) | anyone with `get`, `list` or `watch` on `secrets` in a namespace reads every value |
| **Node scoping** | the kubelet can only read Secrets for pods scheduled to its own node (the Node authorizer and NodeRestriction admission) | a compromised node still exposes the Secrets of every pod on it |
| **tmpfs delivery** | Secret volumes live in memory on the node and disappear with the pod | an environment variable is visible in `/proc/<pid>/environ`, crash dumps and anything that prints the environment |
| **Encryption at rest** (optional) | values are encrypted before they are written to etcd | it protects the datastore and its backups, not the API: the API server decrypts for anyone RBAC allows |

Two consequences shape everything else:

- **Namespace = secret boundary.** Any pod in a namespace can mount any Secret in that
  namespace. So **anyone who can create pods** (or Deployments, Jobs, CronJobs ...) in a
  namespace can read all its Secrets, without any `secrets` permission, by starting a pod
  that mounts them. Fine-grained "only this app may use this Secret" needs separate
  namespaces or an admission policy.
- **`list` and `watch` are reads.** `kubectl get secrets` with `list` returns every value.
  A ClusterRoleBinding with `list secrets` is a cluster-wide credential dump.

### Where credentials leak

Walk this list for every credential:

| Place | How it leaks | Control |
|---|---|---|
| API | over-broad RBAC; any pod-creator in the namespace | least-privilege RBAC ([l01](../l01-multi-tenancy-and-rbac/)), namespace per app, audit logging |
| etcd and its backups | plaintext by default | encryption at rest with a KMS key; protect backups like the secrets themselves |
| Environment variables | `env` dumps at start-up, crash reports, `/proc`, child processes inherit them | deliver as files; never print the environment |
| Logs | debug logging of config or request headers; operators logging objects they reconcile | log hygiene, secret scanning on the log pipeline |
| ConfigMaps | a credential put in the "config" because it was easier | review, scanning, policy |
| Git | committed manifests, Helm values files, `.env` files | never commit values; pre-commit and CI scanning (gitleaks, trufflehog) |
| Annotations | `kubectl apply` stores the whole applied object in `kubectl.kubernetes.io/last-applied-configuration`, so a Secret applied from a file carries its values twice | create Secrets with a controller or server-side apply, not client-side apply from files |
| Helm release records | Helm keeps the rendered release, values included, in a Secret per revision | treat Helm release Secrets as sensitive; keep credentials out of chart values |
| Images | `ENV` or files baked into layers; every layer is downloadable | build-time secrets (BuildKit `--secret`), scanning |
| CI logs, shell history | `--from-literal=password=...` in a script or terminal | read values from files or stdin; mask in CI |

Once a value has been anywhere on this list, assume it's compromised. Deleting the file or
the log line doesn't un-leak it: Git history, log retention and anyone who already copied
it keep it. **Rotate first, then clean up.**

### Encryption at rest

The API server can encrypt resources before writing them to etcd. You give every API
server an `EncryptionConfiguration` file (`--encryption-provider-config`):

```yaml
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
  - resources: ["secrets"]
    providers:
      - kms:                         # first provider: used for every new write
          apiVersion: v2
          name: cloud-kms
          endpoint: unix:///var/run/kms-plugin/socket.sock
      - identity: {}                 # later providers: tried in order for reads
```

The rules that trip people:

- The **first** provider encrypts writes; all of them are tried for reads. Put `identity`
  (plaintext) first and nothing is encrypted.
- Turning encryption on only affects **new writes**. Existing Secrets stay plaintext until
  rewritten: `kubectl get secrets -A -o json | kubectl replace -f -`.
- **Rotation**: add the new key, make it first, rewrite everything, and only then remove the
  old key. Remove it early and reads fail.
- Local key providers (`aescbc`, `aesgcm`, `secretbox`) keep the key in a file on the
  control-plane host, next to etcd: someone with root there has both.
- **Envelope encryption (KMS)**: each object is encrypted with a data encryption key
  (DEK), and the DEK is encrypted by a key encryption key (KEK) that never leaves the
  cloud KMS or HSM. The API server talks to a KMS plugin over a local socket. KMS v2
  (stable since 1.29) caches DEKs so it doesn't call the KMS for every read. Rotating the
  KEK is a KMS operation, and access to the KEK is audited by the cloud. The flip side:
  **if the KMS key is disabled, destroyed or unreachable, the API server can't decrypt
  Secrets**, so the key's IAM and lifecycle are now part of cluster availability.

On managed clusters you don't edit API server flags: GKE calls it **application-layer
secrets encryption** with a Cloud KMS key you own (customer-managed encryption keys,
CMEK, which compliance regimes such as FedRAMP Moderate/High usually expect); EKS calls it
envelope encryption with an AWS KMS key. k3s has its own switch
(`k3s secrets-encrypt`).

### External secret stores

Kubernetes Secrets are a delivery mechanism, not a secret management system: no
versioning, no rotation, no per-read audit outside the cluster, nothing shared across a
fleet of clusters. Large estates keep the source of truth in a store (GCP Secret Manager,
AWS Secrets Manager, HashiCorp Vault) and bring values to pods in one of four ways:

| Pattern | How it works | Lands in etcd? | Notes |
|---|---|---|---|
| **Sync into Secrets**: External Secrets Operator (ESO) | an `ExternalSecret` names the store entry; the operator fetches it (via a `SecretStore`/`ClusterSecretStore`) and writes a normal Secret, refreshing on an interval | yes | apps unchanged; Git holds only the reference; the most common GitOps answer |
| **Mount from the store**: Secrets Store CSI driver + provider | a `SecretProviderClass` names the entries; a CSI volume fetches them when the pod starts and mounts them as files | no, unless you enable its optional sync to a Secret | GKE's Secret Manager add-on is this; fetch failures block pod start |
| **Agent injection**: Vault Agent injector | a mutating webhook adds an init container (and optionally a sidecar) that logs in to Vault with the pod's ServiceAccount token and writes rendered files | no | templates, dynamic short-lived credentials, lease renewal |
| **App calls the store**: SDK + workload identity | the app fetches its own secrets at start-up | no | most control, but couples the app to the store and repeats the work in every service |

Every pattern needs an **identity** for the fetch. On GKE that's Workload Identity
Federation: grant `roles/secretmanager.secretAccessor` on each secret to the Kubernetes
ServiceAccount's principal (or to a Google service account it impersonates), scoped per
secret, not per project ([09/l02](../../09-managed-kubernetes-cloud/l02-workload-identity/)).
On EKS it's IRSA or Pod Identity. With ESO, decide whether one operator identity fetches
for everyone (simple, but that identity can read every tenant's secrets) or each tenant
namespace gets its own `SecretStore` with its own identity (least privilege, more set-up).
Multi-tenant platforms usually choose the second.

### Secrets and GitOps

Git must describe the whole app, but must not hold credential values. Options, from
best to acceptable:

1. **References only**: Git holds `ExternalSecret` or `SecretProviderClass` objects; values
   stay in the store. Nothing to decrypt, nothing to leak.
2. **Encrypted files**: SOPS encrypts the values in a YAML file with a cloud KMS key (or
   age); Argo CD or Flux decrypts at deploy time with an identity that can use the key.
3. **Sealed Secrets**: a controller in the cluster holds a private key; you encrypt with its
   public key into a `SealedSecret` that only that controller (and only for that namespace
   and name) can turn back into a Secret. Workable for a few clusters; each cluster has its
   own key, which multiplies across a fleet, and a leaked controller key exposes every
   sealed value ever committed.

Plain base64 Secret manifests in Git are a leak, however private the repo.

### Rotation

A rotation plan answers: who generates the new value, how both sides switch, and how long
the old one stays valid.

- **Overlap, don't swap.** For a database password: create the new credential, deploy it to
  the clients, confirm they use it, then revoke the old one. Systems that allow two active
  keys (API keys, many databases) make this easy; plan for it where they don't.
- **Delivery must carry the change.** A Secret mounted as a **volume** is updated in the
  pod by the kubelet after a short delay. An **environment variable** never changes, and a
  `subPath` mount never changes: those need a pod restart. Most apps read a file once at
  start-up anyway, so either the app watches the file (or reloads on a signal), or a
  rollout follows the rotation (a checksum annotation, or a controller that restarts
  workloads when their Secrets change).
- **Dynamic secrets** remove most of the problem: Vault's database engine, or cloud IAM
  database login with workload identity, issues a short-lived credential per workload, so
  nothing long-lived exists to leak.

### Least privilege for secrets, as a checklist

- No human role in tenant namespaces with `get`/`list`/`watch` on `secrets`
  ([l01](../l01-multi-tenancy-and-rbac/)); break-glass only.
- ServiceAccounts get `get` on specific `resourceNames` if they must read Secrets through
  the API at all. Most apps should never call the API for secrets: the kubelet delivers
  them.
- `automountServiceAccountToken: false` where a pod doesn't call the API.
- One app per namespace where secrets differ in sensitivity, since anyone who can create
  pods there can mount them.
- Audit policy: `Metadata` level for Secrets (records who read what, never the values).

## Try it

```bash
kubectl config use-context k3d-practice
kubectl create namespace l03-try
```

**1. base64 is not protection, and `list` is a read.**

```bash
kubectl -n l03-try create secret generic db --from-literal=password=hunter2-example
kubectl -n l03-try get secret db -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n l03-try create role lister --verb=list --resource=secrets
kubectl -n l03-try create rolebinding lister --role=lister --user=lin
kubectl -n l03-try get secrets -o jsonpath='{.items[*].data.password}' --as=lin | base64 -d; echo
```

`lin` has no `get`, yet reads the password through `list`.

**2. Pod creation is secret access.** With only `create pods`, a user can read a Secret by
mounting it:

```bash
kubectl -n l03-try create role podmaker --verb=create,get --resource=pods,pods/log
kubectl -n l03-try create rolebinding podmaker --role=podmaker --user=pia
kubectl auth can-i get secrets -n l03-try --as=pia         # no
kubectl -n l03-try run peek --image=busybox:1.36.1 --restart=Never --as=pia \
  --overrides='{"spec":{"containers":[{"name":"peek","image":"busybox:1.36.1","command":["cat","/s/password"],
    "volumeMounts":[{"name":"s","mountPath":"/s"}]}],"volumes":[{"name":"s","secret":{"secretName":"db"}}]}}'
sleep 5; kubectl -n l03-try logs peek --as=pia
```

**3. The environment is a leak; a file is not (as much).**

```bash
kubectl -n l03-try run envy --image=busybox:1.36.1 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"envy","image":"busybox:1.36.1","command":["sleep","3600"],
    "env":[{"name":"DB_PASSWORD","valueFrom":{"secretKeyRef":{"name":"db","key":"password"}}}]}]}}'
kubectl -n l03-try wait --for=condition=Ready pod/envy
kubectl -n l03-try exec envy -- sh -c 'tr "\0" "\n" < /proc/1/environ | grep DB_'
```

Any process that can read `/proc/1/environ` (a debugging tool, a crash reporter, a
compromised dependency) gets it.

**4. The last-applied annotation.** Apply a Secret from a file with client-side apply, then
look at its annotations:

```bash
kubectl -n l03-try create secret generic from-file --from-literal=token=abc123-example \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n l03-try get secret from-file \
  -o jsonpath='{.metadata.annotations.kubectl\.kubernetes\.io/last-applied-configuration}'; echo
```

The value is stored a second time, in the annotation.

**5. Rotation reaches a volume, not an env var.**

```bash
kubectl -n l03-try run filey --image=busybox:1.36.1 --restart=Never \
  --overrides='{"spec":{"containers":[{"name":"filey","image":"busybox:1.36.1","command":["sleep","3600"],
    "volumeMounts":[{"name":"s","mountPath":"/s"}]}],"volumes":[{"name":"s","secret":{"secretName":"db"}}]}}'
kubectl -n l03-try wait --for=condition=Ready pod/filey
kubectl -n l03-try create secret generic db --from-literal=password=rotated-example \
  --dry-run=client -o yaml | kubectl replace -f -
sleep 90
kubectl -n l03-try exec filey -- cat /s/password; echo
kubectl -n l03-try exec envy -- sh -c 'echo $DB_PASSWORD'
```

The file shows the new value (allow up to a minute or two); the environment variable still
shows the old one.

**6. Is this cluster encrypting Secrets at rest?** On k3d:

```bash
docker exec k3d-practice-server-0 k3s secrets-encrypt status
```

On the default practice cluster it says `Disabled`: every Secret is plaintext in the
server's datastore.

**Clean up:**

```bash
kubectl delete namespace l03-try
```

## Common mistakes

- **"It's base64, so it's encrypted."** It isn't. Anyone with the file has the value.
- **Removing a leaked value without rotating it.** History, caches and copies keep it.
- **Granting `list secrets` for a dashboard or a "config loader".** That's every value.
- **Forgetting that pod creation reads Secrets.** Namespaces are the boundary.
- **Credentials in env vars, then a `DEBUG=true` that prints the environment.**
- **Rotating a Secret consumed through `subPath` or an env var, and not restarting.** The
  pod keeps the old value; the next restart switches suddenly, possibly mid-incident.
- **Turning on encryption at rest and assuming existing Secrets are encrypted.** Rewrite
  them.
- **One ESO identity that can read every tenant's secrets.** It's a cluster-wide secret
  reader with extra steps.
- **Deleting the KMS key "because we rotated".** Old data may still need it; the API server
  can't read what it can't decrypt.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Secret store | Secret Manager (regional or automatic replication, versions, rotation notifications) | Secrets Manager (rotation via Lambda), SSM Parameter Store (SecureString) |
| Mount into pods | Secret Manager add-on for GKE (Secrets Store CSI driver with the GCP provider) | Secrets Store CSI driver with the AWS provider |
| Sync into Secrets | External Secrets Operator (`GCPSecretManager` provider) | External Secrets Operator (`AWS` provider) |
| Workload identity for the fetch | Workload Identity Federation for GKE + `roles/secretmanager.secretAccessor` per secret | IRSA or EKS Pod Identity + an IAM policy on the secret ARN |
| Encrypt Secrets in etcd with your key | application-layer secrets encryption with Cloud KMS (CMEK; Cloud HSM-backed keys where required) | envelope encryption with an AWS KMS key |
| Audit reads of the store | Cloud Audit Logs, Data Access logs for Secret Manager | CloudTrail |
| Encrypted files in Git | SOPS with Cloud KMS | SOPS with AWS KMS |

## Check yourself

1. A developer has `create` on Deployments in a namespace but no access to Secrets. Can
   they read the database password stored there?
2. You enable KMS encryption at rest. Which Secrets are now encrypted in etcd, and how do
   you make it all of them?
3. Why does External Secrets Operator not remove the need for encryption at rest, while
   the Secrets Store CSI driver (without sync) mostly does?
4. A password is mounted with `subPath`. You rotate the Secret. What does the app see, and
   when?
5. A value was committed to a private repo six months ago and removed the next day. What
   do you do?
6. What is the availability risk of envelope encryption with a cloud KMS key?

<details>
<summary>Answers</summary>

1. Yes. They can create a Deployment whose pods mount the Secret (or reference it in an
   env var) and print it. Within a namespace, workload creation is Secret access.
2. Only Secrets written after the change. Rewrite the rest so they pass through the new
   provider: `kubectl get secrets -A -o json | kubectl replace -f -`.
3. ESO writes ordinary Kubernetes Secrets, so the values sit in etcd like any other Secret.
   The CSI driver fetches at pod start and mounts files without creating a Secret object
   (unless its sync option is turned on).
4. The old value, until the container restarts: a `subPath` mount is a bind mount of the
   original file and never sees updates.
5. Treat it as leaked: rotate the credential (and revoke the old one), check access logs
   for its use, then clean the history if policy requires. Add scanning so it can't recur.
6. The API server needs the KMS to decrypt DEKs. If the key is disabled, destroyed, loses
   its IAM grant, or the KMS is unreachable (once cached DEKs expire), Secret reads fail and
   workloads that need them can't start.

</details>

## Practice more

- [drills/b11-k8s-sa-token-overreach](../drills/b11-k8s-sa-token-overreach/): a pod's
  ServiceAccount reads Secrets across the cluster.
- [05/l08](../../05-kubernetes-core/l08-config-packaging/): the token-in-a-ConfigMap
  chart bug.

## The challenge

[challenge/README.md](challenge/README.md): a secret scanner caught one leak; sweep the
namespace and the repo for all of them, rotate both compromised credentials, and deliver
them so only the app that needs each one can read it.

## Further reading

- *Production Kubernetes* (Rosso, Lander, Brand & Harris), ch. 7 "Secret Management"
  (encryption at rest, envelope encryption, Vault injection, Sealed Secrets), and ch. 14
  "Application Considerations" (consuming configuration and secrets).
- Kubernetes docs:
  [Secrets](https://kubernetes.io/docs/concepts/configuration/secret/),
  [Good practices for Kubernetes Secrets](https://kubernetes.io/docs/concepts/security/secrets-good-practices/),
  [Encrypting confidential data at rest](https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/),
  [Using a KMS provider for data encryption](https://kubernetes.io/docs/tasks/administer-cluster/kms-provider/),
  [Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/).
- External Secrets Operator: <https://external-secrets.io/> ·
  Secrets Store CSI driver: <https://secrets-store-csi-driver.sigs.k8s.io/> ·
  SOPS: <https://getsops.io/> · Sealed Secrets: <https://github.com/bitnami-labs/sealed-secrets>
- GKE: [Application-layer secrets encryption](https://cloud.google.com/kubernetes-engine/docs/how-to/encrypting-secrets),
  [Secret Manager add-on](https://cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component).
