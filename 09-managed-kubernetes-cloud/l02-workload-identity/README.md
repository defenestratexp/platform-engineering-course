# l02 Workload identity on GKE and EKS

By the end you can set up a pod's cloud identity on GKE (both ways) and on EKS (both ways),
explain each hop a credential takes from the pod to the storage API, and take a "pod gets 403
from GCS" ticket to the broken link in minutes by checking the links in order.

## Why it matters on a platform team

Every service on the platform that touches a bucket, a queue, a secret or a database gets its
credentials this way, and the platform team owns the plumbing: the workload pool, the node
pool settings, the Terraform module that creates service accounts and bindings, the Helm
chart that sets the annotation. When it breaks, the error says "403" and nothing else useful,
and the fix is almost never "add more permissions". It's the wrong principal, the wrong
resource, or a link nobody knew was there.

[f09](../../00-fundamentals/f09-cloud-identity/) introduced the pieces: principals, allow
policies, the two GKE options, IRSA and Pod Identity at a glance. This lesson goes one level
down: what each component does at request time, and how to debug it.

## Concepts

### What "workload identity" replaces

Before it, a pod got cloud credentials in one of two bad ways: a long-lived key file in a
Secret (leaks, never rotated, copied between clusters), or the **node's** identity through
the instance metadata service (every pod on the node shares one identity, so the node gets
the union of every workload's permissions). Workload identity gives each Kubernetes service
account (KSA) its own cloud identity with short-lived, automatically refreshed tokens and no
key material anywhere.

Both clouds build it from the same parts:

1. The cluster signs **service account tokens** (JWTs) for pods. Each token names the pod's
   namespace and KSA.
2. The cloud's **security token service** trusts the cluster's signing key (it's registered
   as an identity provider) and exchanges a KSA token for a cloud token.
3. Something on the node or in the SDK does the exchange so the application code just uses
   default credentials.
4. Ordinary IAM decides what the resulting identity may do.

The differences are in who runs step 3 and how step 2 is configured.

### GKE: Workload Identity Federation for GKE

Turning it on has two parts, and both must be done:

- **Cluster:** a **workload pool**, always `PROJECT_ID.svc.id.goog` (one per project, shared
  by every cluster in the project that enables it). `gcloud container clusters update
  CLUSTER --workload-pool=PROJECT_ID.svc.id.goog`. Autopilot clusters always have it on.
- **Node pool:** the **GKE metadata server**, set as the node pool's workload metadata mode
  `GKE_METADATA` (`--workload-metadata=GKE_METADATA`). New node pools in a cluster with a
  pool get it by default; node pools that existed before you enabled the cluster setting keep
  `GCE_METADATA` until you update them, and updating recreates their nodes.

**The GKE metadata server** runs as a DaemonSet on every node of such a pool. Traffic from pods
to `metadata.google.internal` (`169.254.169.254:80`) is redirected to it instead of the
Compute Engine metadata server. When a client library asks it for a token, it:

1. asks the Kubernetes API server for a short-lived token for the pod's KSA;
2. exchanges that token at Google's **Security Token Service** for a **federated access
   token** for the principal that represents the KSA;
3. if the KSA is annotated with a Google service account (below), uses that federated token
   to ask IAM for an access token **for the GSA**;
4. returns the token to the pod and caches it (they last about an hour).

So the metadata server is the reason the application needs no code changes, and also the
reason the node pool setting matters: on a `GCE_METADATA` node pool nothing intercepts the
request, the real Compute Engine metadata server answers, and the pod gets the **node's**
service account whatever its annotations say. Pods with `hostNetwork: true` never use the
GKE metadata server either; they talk to the Compute Engine one.

#### Option 1: grant IAM to the KSA directly (current default)

The KSA is a principal in its own right. Its identifier:

```
principal://iam.googleapis.com/projects/PROJECT_NUMBER/locations/global/workloadIdentityPools/PROJECT_ID.svc.id.goog/subject/ns/NAMESPACE/sa/KSA_NAME
```

Note the **project number** in the path and the **project ID** in the pool name; mixing them
up gives you a valid-looking member that matches nobody. Grant it roles like any other member:

```bash
gcloud storage buckets add-iam-policy-binding gs://shop-prod-reports \
  --role=roles/storage.objectViewer \
  --member="principal://iam.googleapis.com/projects/418276035921/locations/global/workloadIdentityPools/shop-prod.svc.id.goog/subject/ns/reports/sa/report-builder"
```

There are set forms too: every KSA in a namespace
(`principalSet://.../workloadIdentityPools/PROJECT_ID.svc.id.goog/namespace/NAMESPACE`), and
a KSA by its UID instead of its name (`.../kubernetes.serviceaccount.uid/UID`), which stops a
re-created KSA with the same name from inheriting the grant.

Nothing to annotate, no Google service account to manage. The trade-off: a small number of
Google Cloud APIs don't accept these federated principals; Google keeps a list of supported
products and limitations (linked below), and for those you use option 2.

#### Option 2: impersonate a Google service account (GSA)

The older pattern, still common in big estates. Two pieces, owned by different people:

1. **The KSA asks:** the annotation `iam.gke.io/gcp-service-account: GSA_EMAIL` on the KSA.
2. **The GSA agrees:** on the **GSA's own allow policy**, `roles/iam.workloadIdentityUser`
   for the member `serviceAccount:PROJECT_ID.svc.id.goog[NAMESPACE/KSA_NAME]`.

```bash
gcloud iam service-accounts add-iam-policy-binding report-reader@shop-prod.iam.gserviceaccount.com \
  --role=roles/iam.workloadIdentityUser \
  --member="serviceAccount:shop-prod.svc.id.goog[reports/report-builder]"

kubectl -n reports annotate serviceaccount report-builder \
  iam.gke.io/gcp-service-account=report-reader@shop-prod.iam.gserviceaccount.com
```

Then the **GSA** needs the data permissions (`roles/storage.objectViewer` on the bucket).
The KSA itself needs none.

`roles/iam.workloadIdentityUser` is not `roles/iam.serviceAccountUser`. The first lets the
member get tokens **as** the GSA, which is what the metadata server does. The second lets a
member **attach** the GSA to a resource (a VM, a Cloud Run service): "act as" in a deploy-time
sense. People grant the wrong one because the names are close; the pod then can't get a token.

#### The node service account

Nodes run as a GSA too. Logging and monitoring agents keep using it with Workload Identity on.
Don't use the Compute Engine default service account (historically it had project Editor);
create a dedicated one with `roles/container.defaultNodeServiceAccount`. Then a pod that
accidentally ends up with the node's identity (wrong node pool, host network) gets almost
nothing, and fails loudly instead of quietly working with too much access.

### EKS: IRSA

IAM Roles for Service Accounts. The pieces:

1. **The cluster's OIDC issuer.** Every EKS cluster publishes one
   (`https://oidc.eks.REGION.amazonaws.com/id/ID`, in `aws eks describe-cluster` under
   `identity.oidc.issuer`). It signs projected service account tokens.
2. **An IAM OIDC identity provider** for that issuer, created once per cluster in each
   account that hosts roles for it (`aws iam create-open-id-connect-provider`, or `eksctl utils
   associate-iam-oidc-provider`). A rebuilt cluster has a **new** issuer ID, so it needs a new
   provider even if its name is the same.
3. **The role's trust policy** names the provider as a `Federated` principal, allows
   `sts:AssumeRoleWithWebIdentity`, and pins the token's claims:

   ```json
   {
     "Effect": "Allow",
     "Principal": {"Federated": "arn:aws:iam::111122223333:oidc-provider/oidc.eks.us-east-1.amazonaws.com/id/EXAMPLE0123"},
     "Action": "sts:AssumeRoleWithWebIdentity",
     "Condition": {"StringEquals": {
       "oidc.eks.us-east-1.amazonaws.com/id/EXAMPLE0123:sub": "system:serviceaccount:reports:report-builder",
       "oidc.eks.us-east-1.amazonaws.com/id/EXAMPLE0123:aud": "sts.amazonaws.com"
     }}
   }
   ```

   Without the `sub` condition, **any** service account in the cluster can assume the role.
4. **The KSA annotation** `eks.amazonaws.com/role-arn: ROLE_ARN`.
5. **The Pod Identity webhook** (a mutating admission webhook that EKS runs for you) sees a
   new pod whose KSA has the annotation and adds a projected token volume (audience
   `sts.amazonaws.com`), and the env vars `AWS_ROLE_ARN` and `AWS_WEB_IDENTITY_TOKEN_FILE`.
   It runs **at pod creation only**: annotating the KSA doesn't change pods that are already
   running. Restart them.
6. **The SDK** sees those env vars and calls `sts:AssumeRoleWithWebIdentity` itself; there is
   no node component.

### EKS: Pod Identity

The newer option, designed to remove IRSA's per-cluster IAM work:

- The role trusts the **service principal** `pods.eks.amazonaws.com` for `sts:AssumeRole`
  and `sts:TagSession`. No OIDC provider, no cluster ID in the trust policy, so one role can
  serve many clusters unchanged.
- A **Pod Identity association** in the EKS API maps (cluster, namespace, service account)
  to a role: `aws eks create-pod-identity-association`. Nothing goes on the KSA.
- The **EKS Pod Identity Agent** add-on (`eks-pod-identity-agent`) runs a DaemonSet on the
  nodes. The webhook injects `AWS_CONTAINER_CREDENTIALS_FULL_URI`
  (`http://169.254.170.23/v1/credentials`) and a token file; the SDK asks the agent, which
  calls the EKS Auth API to exchange the token for role credentials.
- Sessions carry **tags** (cluster name, namespace, service account) that policies can use in
  conditions, so one role can still be scoped per namespace with ABAC.

If the agent isn't installed the pod has the env vars but nothing listens on that address:
credential errors, not `AccessDenied`. As with IRSA, pods created before the association
don't have the injected config.

Check current limitations before you choose (as of 2026-12, see the Pod Identity page
below): Pod Identity has historically not been available for pods on Fargate, and needs
recent SDK versions; IRSA works on both.

### Node identity as the fallback

On both clouds, a pod that doesn't get its own identity usually **still gets one**: the
node's. On EKS the SDK's credential chain falls through to the instance metadata service and
the node's instance role, unless you've blocked it (IMDSv2 with a hop limit of 1, or a
NetworkPolicy). On GKE it's a `GCE_METADATA` node pool or a host-network pod. The symptom is
the same and misleading: `AccessDenied` naming a principal you didn't expect. **First find
out who the pod is**, then debug that principal's permissions:

```bash
# EKS
kubectl -n reports exec deploy/report-builder -- aws sts get-caller-identity
# GKE (needs curl in the image): which identity is the metadata server serving?
kubectl -n reports exec deploy/report-builder -- \
  curl -s -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/email
```

On GKE, a GSA email means impersonation is configured, and the node's service account email
means the pod isn't using Workload Identity at all (wrong node pool, or host network). A KSA
using direct grants has no email; the metadata server returns an identifier ending in
`.svc.id.goog` instead (the exact value is version-sensitive, as of 2026-12: see the GKE
authentication troubleshooting page below).

### Troubleshooting "pod gets 403 from GCS"

Walk the chain from the cluster outward; each step is one command and rules out a whole class
of causes. Stop at the first broken link: fixing anything downstream of it changes nothing.

**1. Is Workload Identity Federation on the cluster?**

```bash
gcloud container clusters describe CLUSTER --location=LOCATION \
  --format='value(workloadIdentityConfig.workloadPool)'
```

Empty means off. Every pod is on node credentials. Fix: `clusters update --workload-pool`,
then update each node pool (step 2).

**2. Does the pod's node pool run the GKE metadata server?**

```bash
kubectl -n NS get pod POD -o jsonpath='{.spec.nodeName}'; echo
kubectl get node NODE -o jsonpath='{.metadata.labels.cloud\.google\.com/gke-nodepool}'; echo
gcloud container node-pools describe POOL --cluster=CLUSTER --location=LOCATION \
  --format='value(config.workloadMetadataConfig.mode)'
```

`GCE_METADATA` (or empty on an old pool) means this pod is the node's service account. A
classic way to get here: moving a workload to a spot or GPU pool that was created before WIF
was enabled. Fix: `node-pools update POOL --workload-metadata=GKE_METADATA`. Also check
`hostNetwork` on the pod.

**3. Is the pod running as the KSA you think?**

```bash
kubectl -n NS get pod POD -o jsonpath='{.spec.serviceAccountName}'; echo
```

A Helm chart that doesn't template `serviceAccountName` puts the pod on `default`. Every grant
for the intended KSA is then irrelevant.

**4. GSA design: is the annotation exactly right?**

```bash
kubectl -n NS get sa KSA -o jsonpath='{.metadata.annotations}'; echo
```

Missing, misspelled key (`gcp-service-acount`), or the wrong GSA email. With no valid
annotation the pod falls back to its direct KSA principal, which has no grants in a GSA
design.

**5. GSA design: does the GSA trust this KSA?**

```bash
gcloud iam service-accounts get-iam-policy GSA_EMAIL --format=json
```

Look for `roles/iam.workloadIdentityUser` with member
`serviceAccount:PROJECT_ID.svc.id.goog[NS/KSA]`, character for character. A renamed namespace
or `serviceAccountUser` in place of `workloadIdentityUser` both break it. The pod's error here
comes from the **token** request (the metadata server can't get a GSA token), before Cloud
Storage is ever called.

**6. Does the principal have the permission on the bucket?**

Now you know exactly who the pod is: the GSA, or the KSA's `principal://` identifier. List
every binding that could apply, on the bucket and its parents:

```bash
gcloud storage buckets get-iam-policy gs://BUCKET --format=json
gcloud projects get-iam-policy PROJECT --format=json
# and any folder/org policies; or ask Policy Troubleshooter directly:
gcloud policy-intelligence troubleshoot-policy iam \
  //storage.googleapis.com/projects/_/buckets/BUCKET \
  --principal-email=GSA_EMAIL --permission=storage.objects.get
```

The three ways this goes wrong:

- **Wrong role.** `roles/viewer` (a basic role, for configuration) and
  `roles/storage.legacyBucketReader` (bucket metadata and listing) don't include
  `storage.objects.get`. Listing works and downloading fails: that's the giveaway. Use
  `roles/storage.objectViewer`.
- **Wrong principal.** The binding names a near miss: project ID where the number goes, a
  different namespace, the GSA when the design is direct (or the reverse).
- **Wrong resource.** The right grant on the staging bucket, or in another project.

Also rule out **deny policies** and **VPC Service Controls** perimeters, which deny even
with a correct allow; f09 covers the first, and a perimeter violation has its own error
text mentioning `VPC_SERVICE_CONTROLS`.

**7. Was the grant just made?**

IAM changes are eventually consistent. Google's IAM docs say a change typically takes effect
within about two minutes and can take seven or more in some cases (as of 2026-12; see "Access
change propagation" below). A pipeline that grants and deploys in the same minute will see
403s that fix themselves. Check the audit log for the `SetIamPolicy` time before changing
anything else; then wait and retry, and make the client retry with backoff on startup. The
GKE metadata server itself also needs a few seconds after a pod starts before it answers;
an init container or a retry covers that.

### EKS: the same walk

1. **Who is the pod?** `aws sts get-caller-identity` from inside it. The node role means no
   injection happened: an unannotated KSA, a pod older than the annotation, or no matching
   Pod Identity association.
2. **IRSA: is the pod injected?** `kubectl get pod -o yaml` should show `AWS_ROLE_ARN` and
   the `aws-iam-token` volume. If the KSA is annotated and the pod isn't, restart it.
3. **IRSA: does the OIDC provider exist** for **this** cluster's issuer ID? `aws iam
   list-open-id-connect-providers`. Error: `InvalidIdentityToken: No OpenIDConnect provider
   found in your account for https://oidc.eks...`.
4. **Trust policy.** Federated ARN, `sub` and `aud` must all match this cluster, namespace and
   KSA. Error: `Not authorized to perform sts:AssumeRoleWithWebIdentity`. For Pod Identity,
   the trust must name `pods.eks.amazonaws.com` with both actions.
5. **Pod Identity: association and agent.** `aws eks list-pod-identity-associations`, `aws
   eks list-addons`. No agent gives connection errors to `169.254.170.23`.
6. **The role's permissions**, then bucket policy, SCPs, KMS key policy (f09's evaluation
   order). A policy on `arn:aws:s3:::bucket` (the bucket) instead of `arn:aws:s3:::bucket/*`
   (its objects) is the classic `GetObject` failure.

## Try it

Read a real-shaped chain. From this lesson's directory, using the challenge fixtures:

```bash
cd challenge/scenarios
# The intended design and the failing request of every GKE scenario
jq -r '"\(.id)  \(.design)"' G*/ticket.json
# Which node pool is each pod on, and what metadata mode does that pool run?
for d in G*/; do
  node=$(awk '/nodeName:/ {print $2}' "$d/pod.yaml")
  pool=$(jq -r --arg n "$node" '.nodes[] | select(.name == $n) | .labels["cloud.google.com/gke-nodepool"]' "$d/nodes.json")
  mode=$(jq -r --arg p "$pool" '.nodePools[] | select(.name == $p) | .config.workloadMetadataConfig.mode' "$d/node-pools.json")
  echo "$d $pool $mode"
done
# Every member that holds a role with storage.objects.get on a scenario's bucket
jq -r --slurpfile r roles.json '
  to_entries[] | select(.key != "_command") | .key as $b | .value.bindings[]
  | select(($r[0][.role] // []) | index("storage.objects.get")) | "\($b) \(.role) \(.members[])"' \
  G01/bucket-iam-policies.json
```

Explain each line of output in one sentence before moving on. The last command, run over every
scenario and compared with the principal you worked out, is most of a debugger.

If you have a GCP project (or AWS account) and a small budget, the ☁ lab in
[challenge/cloud-lab/](challenge/cloud-lab/) builds a tiny cluster with one broken link to find
for real.

## Common mistakes

- **Adding permissions before finding the principal.** The pod is the node's service account,
  you grant the GSA more roles, nothing changes. Ask the metadata server or `sts
  get-caller-identity` first.
- **`serviceAccountUser` instead of `workloadIdentityUser`** on the GSA.
- **Project ID instead of project number** in a `principal://` member (and the reverse in the
  pool name).
- **Updating a node pool to `GKE_METADATA` in business hours.** It recreates the nodes; treat
  it like an upgrade (l01).
- **IRSA trust policy with only `aud`**, or `StringLike` with `*` on `sub`: every service
  account in the cluster can assume the role.
- **Rebuilt EKS cluster, same name.** New issuer ID, so a new OIDC provider and new trust
  policies (or move to Pod Identity, which avoids this).
- **Annotating and not restarting** (IRSA and Pod Identity both inject at pod creation).
- **Treating 403 right after a grant as a wrong grant.** Check the time; wait out propagation.

## AWS ↔ GCP

| | GKE | EKS |
|---|---|---|
| Turn it on | cluster workload pool + `GKE_METADATA` node pools | IAM OIDC provider per cluster (IRSA); agent add-on (Pod Identity) |
| Pod's identity, direct | KSA `principal://` identifier, granted on resources | n/a: always an IAM role |
| Pod's identity via a cloud identity | GSA, via annotation + `workloadIdentityUser` on the GSA | IAM role, via KSA annotation + trust policy (IRSA) or association (Pod Identity) |
| Who exchanges the token | GKE metadata server on the node | the SDK (IRSA); Pod Identity Agent on the node |
| Trust is written on | the GSA's allow policy | the role's trust policy |
| Applies to running pods? | not documented as needing a restart; restart if in doubt | no: injected at creation, restart pods |
| Fallback when it's missing | node's GSA (GCE_METADATA pool, host network) | node's instance role via IMDS |
| "Who am I" in the pod | metadata server `.../service-accounts/default/email` | `aws sts get-caller-identity` |
| Propagation | IAM changes: about 2 minutes, sometimes longer | IAM changes: eventually consistent, usually seconds |

## Check yourself

1. A pod's KSA is annotated with a GSA, the GSA has `workloadIdentityUser` for the KSA and
   `objectViewer` on the bucket, yet the 403 names the node's service account. Name two
   causes.
2. Why can't you write `serviceAccount:shop-prod.svc.id.goog[reports/report-builder]` on the
   bucket and skip the GSA? What do you write instead?
3. What does `roles/storage.legacyBucketReader` let a pod do, and what is the symptom when
   it's the only role?
4. An EKS cluster was rebuilt with the same name and every IRSA workload fails with
   `InvalidIdentityToken`. Why, and why would Pod Identity have avoided it?
5. You annotated a KSA for IRSA and `get-caller-identity` still shows the node role. What's
   the next command?
6. Terraform granted access and the deploy ran 30 seconds later. Errors for a minute, then
   success. Bug?

<details>
<summary>Answers</summary>

1. The pod's node pool runs `GCE_METADATA` (or the cluster has no workload pool), or the pod
   uses `hostNetwork: true`. In both cases the Compute Engine metadata server answers with
   the node's identity.
2. That member is the identity used in the GSA's `workloadIdentityUser` binding, for
   impersonation. To grant the KSA directly, use its `principal://` identifier (project
   number, workload pool, namespace, KSA) as the member on the bucket.
3. Read bucket metadata and list objects (`storage.buckets.get`, `storage.objects.list`).
   Listing works, downloads get 403, because it lacks `storage.objects.get`.
4. A new cluster has a new OIDC issuer ID, so IAM has no provider for it and the trust
   policies name the old provider. Pod Identity roles trust `pods.eks.amazonaws.com` and the
   association is per cluster in the EKS API, so no IAM change is needed.
5. `kubectl rollout restart deployment/NAME -n NS`: the webhook only injects at pod creation.
   Then check the pod spec has `AWS_ROLE_ARN`.
6. No. IAM propagation. Make the client retry with backoff, or have the pipeline wait before
   deploying; don't change the grant.

</details>

## The challenge

[challenge/README.md](challenge/README.md): offline, no cloud account. Nineteen broken
workloads (twelve GKE, seven EKS) as `gcloud`/`aws`/`kubectl` output; name the first broken
link and write the one command that fixes it, optionally as a debugger program. Optional ☁
labs build the same kind of break on a real GKE or EKS cluster.

## Further reading

- *Mastering Elastic Kubernetes Service on AWS*, 2nd ed. (Orr): ch 17 (IAM for applications:
  IRSA and Pod Identity).
- *AWS for Solutions Architects*, 2nd ed.: ch 8 (IAM roles, STS and policy evaluation).
- Workload Identity Federation for GKE (concepts, metadata server, limitations):
  <https://cloud.google.com/kubernetes-engine/docs/concepts/workload-identity>
- Authenticate to Google Cloud APIs from GKE workloads (both options, step by step):
  <https://cloud.google.com/kubernetes-engine/docs/how-to/workload-identity>
- Products and limitations for federated principals (version-sensitive, as of 2026-12):
  <https://cloud.google.com/iam/docs/federated-identity-supported-services>
- Access change propagation (IAM eventual consistency):
  <https://cloud.google.com/iam/docs/access-change-propagation>
- Cloud Storage IAM roles: <https://cloud.google.com/storage/docs/access-control/iam-roles>
- Policy Troubleshooter: <https://cloud.google.com/policy-intelligence/docs/troubleshoot-access>
- Troubleshoot GKE authentication (Workload Identity errors, metadata server identifiers):
  <https://cloud.google.com/kubernetes-engine/docs/troubleshooting/authentication>
- GKE least-privilege node service account:
  <https://cloud.google.com/kubernetes-engine/docs/how-to/service-accounts>
- IRSA: <https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html>
- IRSA trust policy and OIDC provider:
  <https://docs.aws.amazon.com/eks/latest/userguide/associate-service-account-role.html>
- EKS Pod Identity (and its restrictions, version-sensitive):
  <https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html>
- Pod Identity role trust policy: <https://docs.aws.amazon.com/eks/latest/userguide/pod-id-role.html>
- Kubernetes service account token projection:
  <https://kubernetes.io/docs/concepts/security/service-accounts/>
