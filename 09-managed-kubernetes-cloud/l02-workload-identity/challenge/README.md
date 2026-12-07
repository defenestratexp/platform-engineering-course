# l02 challenge: the identity chain debugger

**Type:** break/fix, offline (diagnose and write the fix). **Time:** 60-90 minutes.
**Needs:** Python 3 (for `verify.sh`), `jq` if you like. No cloud account, no spend. There is
an optional ☁ lab that does the same on real clusters: [cloud-lab/](cloud-lab/).

## The tickets

Nineteen workloads, twelve on GKE and seven on EKS, can't read their object from Cloud
Storage or S3. Each one has a ticket and a snapshot of everything you would collect while
debugging it, as the JSON and YAML that `gcloud`, `aws` and `kubectl` print (trimmed to the
fields that matter, with the command that produced it in `_command`).

```
scenarios/
  roles.json                   permissions in the GCP roles that appear below
  G01 ... G12/                 GKE
    ticket.json                the ticket, the intended design, the failing request
    project.json               project ID and number
    cluster.json               the cluster (is Workload Identity Federation on?)
    node-pools.json            node pools and their metadata mode
    nodes.json                 which node belongs to which pool
    ksa.yaml, pod.yaml         the Kubernetes service account and one running pod
    gsa-iam-policy.json        the Google service account's own allow policy (GSA designs only)
    bucket-iam-policies.json   the allow policy of each relevant bucket
    project-iam-policy.json    the project's allow policy
    audit-log.json             recent IAM changes
  E01 ... E07/                 EKS
    ticket.json, cluster.json, oidc-providers.json, addons.json,
    pod-identity-associations.json, role.json (with the trust policy),
    role-policies.json, ksa.yaml, pod.yaml,
    caller-identity.txt        `aws sts get-caller-identity` run inside the pod
```

Every scenario has **exactly one** fault. For each, write in `work/answers.txt` the **link
code** of the broken link and the **one command** that repairs it.

## The chain, and the link codes

Walk the chain in this order; the code is the **first** link that is broken.

**GKE** (the ticket's `design` says whether the workload should impersonate a Google service
account or be granted IAM directly as its Kubernetes service account):

| # | Link | Code when it's broken |
|---|---|---|
| 1 | The cluster has a workload pool | `WORKLOAD_POOL_DISABLED` |
| 2 | The pod's node pool runs the GKE metadata server | `NODE_POOL_METADATA` |
| 3 | The pod runs as the intended Kubernetes service account | `POD_SERVICE_ACCOUNT` |
| 4 | GSA design: the KSA carries the right annotation | `KSA_ANNOTATION` |
| 5 | GSA design: the GSA grants `roles/iam.workloadIdentityUser` to this KSA | `GSA_TRUST` |
| 6 | The principal the pod ends up as has a role with `storage.objects.get` on the bucket or a parent | one of the three below |
| 7 | The grant is new enough that IAM may not have propagated it yet | `PROPAGATION` |

For link 6, pick the code that describes what is there:

- `WRONG_ROLE`: the principal has bindings on the bucket or its parents, but none of those
  roles contains the permission.
- `WRONG_RESOURCE`: the principal has a role with the permission, but on a resource that
  isn't the bucket or one of its parents.
- `WRONG_PRINCIPAL`: a binding with a suitable role exists on the bucket or a parent, but
  its member isn't exactly the pod's principal.

**EKS** (the ticket's `design` says IRSA or Pod Identity):

| # | Link | Code |
|---|---|---|
| 1 | IRSA: the running pod has the injected token and environment | `POD_NOT_RESTARTED` |
| 1 | Pod Identity: an association exists for this cluster, namespace and service account | `POD_IDENTITY_ASSOCIATION` |
| 2 | IRSA: IAM has an OIDC provider for the cluster's issuer | `OIDC_PROVIDER` |
| 2 | Pod Identity: the Pod Identity Agent add-on is installed | `POD_IDENTITY_AGENT` |
| 3 | The role's trust policy accepts this pod | `TRUST_POLICY` |
| 4 | The role's permission policy allows the request | `ROLE_PERMISSIONS` |

## The fix command

One command, written as you would type it, that repairs the broken link. `verify.sh` parses it,
so flag order, quoting, and `--flag=value` versus `--flag value` don't matter. These forms are
understood:

```text
gcloud storage buckets add-iam-policy-binding gs://BUCKET --member=MEMBER --role=ROLE
gcloud projects add-iam-policy-binding PROJECT --member=MEMBER --role=ROLE
gcloud iam service-accounts add-iam-policy-binding GSA_EMAIL --member=MEMBER --role=ROLE
gcloud container node-pools update POOL --cluster=CLUSTER --location=LOCATION --workload-metadata=MODE
gcloud container clusters update CLUSTER --location=LOCATION --workload-pool=POOL
kubectl annotate serviceaccount KSA -n NAMESPACE KEY=VALUE
kubectl set serviceaccount deployment/NAME KSA -n NAMESPACE
kubectl patch deployment NAME -n NAMESPACE -p 'JSON'
kubectl rollout restart deployment/NAME -n NAMESPACE
aws iam update-assume-role-policy --role-name ROLE --policy-document file://work/FILE.json
aws iam put-role-policy --role-name ROLE --policy-name NAME --policy-document file://work/FILE.json
aws iam create-open-id-connect-provider --url ISSUER_URL --client-id-list AUDIENCE
eksctl utils associate-iam-oidc-provider --cluster CLUSTER --approve
aws eks create-addon --cluster-name CLUSTER --addon-name ADDON
aws eks create-pod-identity-association --cluster-name C --namespace NS --service-account SA --role-arn ARN
none
```

House rules, so every scenario has one right answer:

- Grant the narrowest thing that works: object reads get `roles/storage.objectViewer` **on
  the bucket**; S3 reads get `s3:GetObject` on the bucket's objects, with no wildcard
  actions and no `"Resource": "*"`.
- Follow the ticket's `design`. Don't switch a GSA design to direct grants or IRSA to Pod
  Identity.
- Fix the platform, not the workload's placement: if the pod is on a pool, it stays there.
- An IRSA trust policy has one statement: the cluster's OIDC provider as `Federated`,
  `sts:AssumeRoleWithWebIdentity`, and `StringEquals` on both `:sub` and `:aud`. Write fix
  documents as JSON files in `work/` and point at them with `file://work/NAME.json` (paths are
  relative to this `challenge/` directory).
- `none` means no change: the right action is to wait (and say how long in your notes).

## Setup

```bash
./setup.sh                    # copies the answer template to work/answers.txt
```

## Done when

`./verify.sh` prints PASS. Per platform it tells you how many link codes and how many fixes are
wrong, not which ones. A fix command it can't parse is reported by scenario ID.

## Rules

- Work each scenario in `MY-NOTES.md` first: the principal the pod actually gets, then each
  link in order, with the file and field that proves it. Don't guess-and-check against
  `verify.sh`.
- Don't edit `scenarios/` or `verify.sh`.
- Optional, and recommended: write the debugger. A program in `work/` (Go or Python) that
  reads one scenario directory and prints `ID LINK_CODE FIX_COMMAND`. If its output for all
  nineteen passes, it walks the chain correctly. Then point it at the real outputs from the
  ☁ lab.

## Clean up

```bash
./teardown.sh                 # removes work/
```
