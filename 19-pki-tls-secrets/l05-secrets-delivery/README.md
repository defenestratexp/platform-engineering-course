# l05 Secrets: stores, identity and delivery

By the end you can design how credentials get from a cloud secret store to a pod on a
multi-tenant platform: which identity fetches each one and what it may read, how External
Secrets Operator and the Secrets Store CSI driver differ in what they expose, how the GKE
pieces (Secret Manager, Workload Identity Federation, Cloud KMS, application-layer
secrets encryption) fit together, and how a rotation travels end to end.

[07/l03](../../07-kubernetes-production/l03-secrets-management/) covered what a Secret
object protects, the leak paths inside a namespace, encryption at rest, and the four
delivery patterns. Read it first; this lesson doesn't repeat it. Here the question is the
platform design around an external store: **identity, scope, and the rotation path.**

## Why it matters on a platform team

Once secrets live in a store, the store's access model becomes the platform's security
boundary. The usual first design is one operator identity that can read everything, used
by every namespace, because it's quick. It turns every namespace into a reader of every
other team's credentials. The work is to give each tenant its own identity scoped to its
own entries, make rotation reach running pods without an outage, and prove both to an
auditor.

## Concepts

### The pipeline, and who holds what at each hop

```
Secret Manager entry (versions)                  owner: the team; IAM per entry
   │  read by an identity  ──────────────────────  Workload Identity: a KSA, or a GSA it impersonates
   ▼
ESO / CSI driver fetches                          ESO: on refreshInterval;  CSI: at pod start (+ rotation poll)
   │
   ▼
Kubernetes Secret (ESO, or CSI sync)  or  tmpfs file only (CSI)
   │  read by: anyone with get/list secrets here, anyone who can create pods here
   ▼
kubelet projects it into the pod                  volume: updated in place (≈1 min);  env / subPath: never
   │
   ▼
the application                                    reads once, or watches / reloads
```

Every hop has a scope question (who else can read it here?) and a timing question (how
long until a change arrives?). A design review walks this diagram twice.

### Secret Manager, briefly

A GCP **secret** is a named container; its value lives in immutable **versions**
(`projects/P/secrets/S/versions/3`, or the alias `latest`). Relevant behaviour:

- **IAM on each secret.** `roles/secretmanager.secretAccessor` granted on one secret, to
  one principal, is the least-privilege grant. Granting it on the project gives the
  principal every secret in the project.
- **Versions are how rotation works.** Add a version; consumers that ask for `latest`
  pick it up on their next fetch; disable the old version once nothing uses it; destroy it
  later. Pinning a version number in a consumer means a rotation never reaches it.
- **Rotation schedules** publish a notification to Pub/Sub on a schedule; something you
  write (a Cloud Run job, a function) generates the new value and adds the version. Secret
  Manager doesn't change values itself.
- **Replication**: automatic (Google chooses locations) or user-managed (you choose
  regions, for data-residency rules); regional secrets also exist. Check the current docs
  for which features each mode supports.
- **CMEK**: versions can be encrypted with your own Cloud KMS key; if the key is disabled,
  the secret can't be read.
- **Audit**: Data Access audit logs record each `AccessSecretVersion` call (they are
  usually off by default and must be enabled), which is your "who read the payments key"
  answer.

AWS Secrets Manager is the same shape (secrets, versions with staging labels such as
`AWSCURRENT`, resource policies, managed rotation via Lambda, CloudTrail).

### The identity that fetches

From [09/l02](../../09-managed-kubernetes-cloud/l02-workload-identity/): with Workload
Identity Federation for GKE, a Kubernetes ServiceAccount is itself an IAM principal:

```
principal://iam.googleapis.com/projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/PROJECT_ID.svc.id.goog/subject/ns/NAMESPACE/sa/KSA
```

so a grant can name exactly one namespace's ServiceAccount:

```bash
gcloud secrets add-iam-policy-binding payments-db-password \
  --role=roles/secretmanager.secretAccessor \
  --member="principal://iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools/my-proj.svc.id.goog/subject/ns/payments/sa/secret-reader"
```

(Or the older pattern: the KSA impersonates a Google service account that holds the
grant.) Now the question is **which ServiceAccount does the fetching**:

| Who fetches | Identity | Blast radius |
|---|---|---|
| ESO controller, `ClusterSecretStore` with no per-store auth | the controller's own KSA | every secret any tenant needs, readable from any namespace that can create an ExternalSecret |
| ESO with a `ClusterSecretStore` using a dedicated KSA | that one KSA | same: one identity, all tenants |
| ESO with a namespaced `SecretStore` per tenant, `auth.workloadIdentity.serviceAccountRef` pointing at the tenant's own KSA | one KSA per tenant | that tenant's entries |
| CSI driver (GKE Secret Manager add-on) | the pod's own KSA | that workload's entries |
| the app, with the client library | the pod's own KSA | that workload's entries |

Two subtleties:

- **Anyone who can create a `SecretStore` in a namespace can make ESO act as any KSA in
  that namespace.** ESO requests tokens for the KSA you name. So the namespace is still
  the boundary, as in 07/l03; don't put two trust levels in one namespace.
- **A `ClusterSecretStore` can be fenced** with `spec.conditions` (namespace names,
  selectors or regexes that may use it). That keeps a shared store for genuinely shared
  values (a public API endpoint's CA bundle) without opening it to every namespace.

### External Secrets Operator in more depth

07/l03 introduced ESO as "sync into Secrets". The parts that matter for platform design:

- **`refreshInterval`** is how often ESO re-reads the store, per ExternalSecret. `1h` is
  common; `24h` means a rotation can take a day to arrive; `0` means fetch once. Every
  refresh is an API call: thousands of ExternalSecrets at `30s` add up against store quotas
  and, on Secret Manager, against per-access billing.
- **`target.creationPolicy`**: `Owner` (ESO owns the Secret; deleting the ExternalSecret
  deletes it), `Orphan`, `Merge` (add keys to a Secret something else owns), `None`.
  `deletionPolicy` decides what happens when the remote entry disappears: `Retain`
  (keep the last value; usually right), `Delete`, `Merge`.
- **`dataFrom.find`** pulls every entry matching a name regex or tags: convenient, and a
  way to pull far more than you meant to. Prefer explicit `data` entries.
- **Templates** shape the target Secret (build a connection string, set the type to
  `kubernetes.io/dockerconfigjson` or `kubernetes.io/tls`).
- **`PushSecret`** goes the other way (cluster to store), for example to publish a
  certificate cert-manager issued.
- **Generators** create values (random passwords, short-lived registry tokens, cloud
  credentials) instead of fetching them.
- **The controller is powerful**: it can read and write Secrets in every namespace and
  create tokens for any ServiceAccount. Its namespace, its upgrades and its RBAC are
  platform-critical.

The output is still a Kubernetes Secret, so every in-cluster control from 07/l03 (RBAC,
encryption at rest, no `list` grants) still applies.

### The Secrets Store CSI driver and GKE's add-on

The CSI driver fetches at pod start and mounts the values as files in a tmpfs volume;
nothing is written to etcd unless you turn on its optional sync to a Secret.

- Identity: on GKE the fetch uses the **pod's own** KSA via Workload Identity, so the grant
  is per workload, which is finer than ESO's per-store identity.
- Rotation: with rotation enabled, the driver re-reads on a poll interval and rewrites the
  files; the app must reload them. Same per-access cost note as ESO.
- Failure mode: if the store or the identity is broken, **the pod doesn't start**
  (`FailedMount`). With ESO, the last synced Secret keeps working. Pick based on which
  failure you'd rather have.
- GKE offers a managed **Secret Manager add-on** (the CSI driver plus Google's provider);
  check the current docs for its API version and whether it supports rotation and sync
  on your GKE version.

### Encryption at rest on GKE

07/l03 covered `EncryptionConfiguration` and envelope encryption. On GKE you don't edit API
server flags; you enable **application-layer secrets encryption** with a Cloud KMS key:

```bash
gcloud container clusters update CLUSTER --location=REGION \
  --database-encryption-key=projects/P/locations/REGION/keyRings/R/cryptoKeys/K
```

- GKE already encrypts etcd's storage; this adds a layer with **your** key, so that
  key's IAM, audit log and lifecycle control access to Secrets at rest.
- The **GKE service agent** needs `roles/cloudkms.cryptoKeyEncrypterDecrypter` on the key,
  and the key must be in the same location as the cluster (check current docs).
- Enabling it re-encrypts existing Secrets in the background; rotating the KMS key's
  primary version affects new writes, and old versions must stay enabled until data is
  rewritten.
- **Disabling or destroying the key makes the cluster's Secrets unreadable.** Cloud KMS
  schedules destruction (30 days by default) precisely so that mistake can be undone; set
  an alert on key state changes.

On EKS the equivalent is envelope encryption with an AWS KMS key (recent versions turn it on
by default with an AWS-owned key; you can supply your own; check the current docs).

### Choosing a delivery pattern on a GCP platform

| Situation | Usual answer |
|---|---|
| Many teams, GitOps, apps expect env vars or Secrets | ESO, a `SecretStore` per namespace with its own KSA, entries granted per secret |
| High-value credentials that must never be in etcd | CSI driver / Secret Manager add-on, pod's own KSA |
| Values must be reviewed in Git (rare for credentials) | SOPS with a Cloud KMS key, decrypted by the GitOps tool's identity |
| Short-lived database credentials | IAM database authentication (Cloud SQL) or Vault dynamic secrets: no stored password at all |
| Credentials for Google APIs | none: Workload Identity gives the pod a token; never a key file |

The last row is the most common win: many "secrets" on GKE are service account keys that
Workload Identity makes unnecessary.

### Rotation, end to end

For a database password delivered by ESO as a volume:

1. Generate the new value and add it as a new version in the store (the old one stays
   valid in the database: overlap, 07/l03).
2. ESO sees it on its next refresh (`refreshInterval`) and updates the Secret.
3. The kubelet updates the projected file on its next sync (typically within a minute or
   so). Env vars and `subPath` mounts never update.
4. The app reads the new file on its next connection, or on a reload signal, or after a
   rollout triggered by a controller that watches Secrets (Reloader, or a checksum
   annotation).
5. Once every consumer uses the new value (logs, database session metrics), revoke the old
   one and disable the old version.

Worst-case propagation is the sum: `refreshInterval` + kubelet sync + app reload. Write it
down per secret; it's the number an incident needs.

## Try it

Uses the `course-m19` cluster (`../lib-m19/course-m19.sh up` from this lesson's directory,
or after the challenge's `setup.sh`). A namespace stands in for the store, as in the
challenge.

```bash
alias kx='kubectl --context k3d-course-m19'
kx create namespace try-store; kx create namespace try-app
kx -n try-store create secret generic mine --from-literal=value=v1-example
kx -n try-store create secret generic theirs --from-literal=value=not-for-you
kx -n try-app create serviceaccount reader
kx -n try-store create role read-mine --verb=get --resource=secrets --resource-name=mine
kx -n try-store create rolebinding read-mine --role=read-mine --serviceaccount=try-app:reader
```

**1. A per-tenant store and two ExternalSecrets:**

```bash
kx apply -f - <<'EOF'
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata: {name: store, namespace: try-app}
spec:
  provider:
    kubernetes:
      remoteNamespace: try-store
      server:
        caProvider: {type: ConfigMap, name: kube-root-ca.crt, key: ca.crt}
      auth:
        serviceAccount: {name: reader}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: {name: mine, namespace: try-app}
spec:
  refreshInterval: 15s
  secretStoreRef: {kind: SecretStore, name: store}
  target: {name: mine}
  data: [{secretKey: value, remoteRef: {key: mine, property: value}}]
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: {name: theirs, namespace: try-app}
spec:
  refreshInterval: 15s
  secretStoreRef: {kind: SecretStore, name: store}
  target: {name: theirs}
  data: [{secretKey: value, remoteRef: {key: theirs, property: value}}]
EOF
sleep 10; kx -n try-app get externalsecret
```

`mine` is `SecretSynced`; `theirs` is `SecretSyncedError`. The ExternalSecret only says
`could not get secret data from provider`; the reason is in the controller's log:

```bash
kx -n external-secrets logs deploy/external-secrets | grep try-app | grep -o 'forbidden[^,]*' | head -1
```

`forbidden`: the grant on one named entry is what stopped it, exactly as an IAM binding
on one Secret Manager secret would.

**2. Rotation reaches the Secret, not the env var.** Change the store value and watch:

```bash
kx -n try-store patch secret mine -p '{"stringData":{"value":"v2-example"}}'
sleep 20; kx -n try-app get secret mine -o jsonpath='{.data.value}' | base64 -d; echo
```

**3. The `can-i` view of the same boundary:**

```bash
kx auth can-i get secrets/theirs -n try-store --as=system:serviceaccount:try-app:reader
kx auth can-i list secrets -n try-store --as=system:serviceaccount:try-app:reader
```

**Clean up:** `kx delete namespace try-app try-store`.

## Common mistakes

- **One `ClusterSecretStore` with a store-wide identity for every namespace.** Every
  tenant can read every tenant's entries by writing an ExternalSecret.
- **`roles/secretmanager.secretAccessor` on the project** instead of on each secret.
- **Pinning `versions/3`** in a consumer, so rotation never arrives.
- **`refreshInterval: 24h`** on a credential you might need to rotate in an incident.
- **Env vars for rotated values.** The pod keeps the old value until it restarts.
- **Assuming ESO keeps secrets out of etcd.** It writes Secrets; only the CSI driver
  without sync avoids that.
- **Disabling a KMS key used for application-layer encryption** "because it looked
  unused".
- **Service account key files in Secret Manager** for Google APIs, when Workload Identity
  makes them unnecessary.
- **Data Access audit logs left off**, so nobody can answer who read a leaked credential.

## AWS ↔ GCP

| Need | GCP | AWS |
|---|---|---|
| Secret store | Secret Manager (versions, aliases, rotation notifications via Pub/Sub, CMEK, regional or replicated) | Secrets Manager (versions and staging labels, managed rotation with Lambda, KMS); SSM Parameter Store for config |
| Pod identity for the fetch | Workload Identity Federation for GKE: the KSA as a principal, or impersonating a GSA | IRSA or EKS Pod Identity |
| Least-privilege grant | `secretAccessor` on one secret for one KSA principal | IAM policy on one secret ARN, or a resource policy on the secret |
| Sync into Secrets | ESO `gcpsm` provider with `auth.workloadIdentity` | ESO `aws` provider with IRSA (`auth.jwt.serviceAccountRef`) |
| Mount without etcd | Secret Manager add-on for GKE (CSI) | Secrets Store CSI driver + AWS provider |
| Encrypt Secrets in etcd | application-layer secrets encryption with Cloud KMS | EKS envelope encryption with KMS |
| Audit reads | Data Access audit logs for Secret Manager | CloudTrail `GetSecretValue` events |

## Check yourself

1. A shared `ClusterSecretStore` uses one KSA that can read the whole store. Exactly who
   can read the payments team's database password?
2. With ESO, why is a per-namespace `SecretStore` with its own KSA not a complete fix if two
   teams share a namespace?
3. What is the worst-case time for a rotated value to reach an app that reads a mounted
   file on each new connection? What are the terms?
4. When would you choose the CSI driver over ESO, and what failure do you accept?
5. Your colleague proposes disabling the Cloud KMS key version used for application-layer
   secrets encryption because a newer version exists. What do you check first?
6. Name two GCP "secrets" that shouldn't exist at all on a well-built GKE platform.

<details>
<summary>Answers</summary>

1. Anyone who can create an ExternalSecret in any namespace allowed to use that store
   (by default, every namespace), plus everyone who can read the resulting Secrets. The
   store identity's scope, not the team's, is the boundary.
2. ESO acts as whichever KSA a `SecretStore` names, and anyone who can create a
   `SecretStore` in the namespace can name any KSA there. Within a namespace there's no
   separation; split the teams into namespaces.
3. `refreshInterval` (ESO re-reads the store) + the kubelet's sync and cache delay
   (about a minute) + the time until the app opens a new connection. With an env var or
   `subPath` mount, it's "until the next restart".
4. When the value must never be stored in etcd, or each workload needs its own identity
   for the fetch. The pod fails to start if the store or identity is broken, where ESO
   would keep serving the last value.
5. Whether any data is still encrypted with that version (it is, until everything is
   rewritten), so disabling it would make those Secrets unreadable. Re-encrypt first, then
   disable, and keep it restorable during the destruction delay.
6. Service account key files for Google APIs (Workload Identity replaces them), and static
   database passwords where Cloud SQL IAM authentication can be used.

</details>

## The challenge

[challenge/README.md](challenge/README.md): the platform's v1 secret delivery lets every
namespace read every team's entries. Give each team its own scoped identity and store,
close the in-namespace leak, and make a rotation in the store reach the running pod.

## Further reading

- *Kubernetes Secrets Management* (Soto Bueno & Block): ch. 3 (Sealed Secrets, SOPS and
  key rotation), ch. 4 (encryption at rest and KMS envelope encryption), ch. 5 (Vault and
  the Kubernetes auth method, secret zero), ch. 6 (the Secrets Store CSI driver, cloud
  providers, rotation), ch. 8 (secrets in GitOps delivery).
- *Production Kubernetes* (Rosso et al.), ch. 7 "Secret Management" and ch. 10 "Identity"
  (platform-mediated identity, IRSA).
- External Secrets Operator: [Kubernetes provider](https://external-secrets.io/latest/provider/kubernetes/),
  [Google Secret Manager provider](https://external-secrets.io/latest/provider/google-secrets-manager/),
  [ClusterSecretStore conditions](https://external-secrets.io/latest/api/clustersecretstore/),
  [security best practices](https://external-secrets.io/latest/guides/security-best-practices/).
- Google Cloud: [Secret Manager access control](https://cloud.google.com/secret-manager/docs/access-control),
  [rotation schedules](https://cloud.google.com/secret-manager/docs/secret-rotation),
  [Workload Identity Federation for GKE](https://cloud.google.com/kubernetes-engine/docs/how-to/workload-identity),
  [application-layer secrets encryption](https://cloud.google.com/kubernetes-engine/docs/how-to/encrypting-secrets),
  [Secret Manager add-on for GKE](https://cloud.google.com/secret-manager/docs/secret-manager-managed-csi-component).
- AWS: [Secrets Manager rotation](https://docs.aws.amazon.com/secretsmanager/latest/userguide/rotating-secrets.html),
  [EKS envelope encryption](https://docs.aws.amazon.com/eks/latest/userguide/envelope-encryption.html).
