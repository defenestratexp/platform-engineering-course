# l02 ☁ cloud lab (GKE): a broken impersonation chain, for real

**☁ cloud · ☁ untested: validate only.** This Terraform has been checked with
`terraform init -backend=false`, `fmt -check` and `validate`, never applied. Expect to fix
small things on first run, and tell the course maintainers what you changed.

**Cost (estimate, as of 2026-12; check <https://cloud.google.com/kubernetes-engine/pricing> and
<https://cloud.google.com/compute/vm-instance-pricing>):**

| Item | Approx. per hour |
|---|---|
| GKE cluster management fee (zonal Standard) | $0.10 (the GKE free tier credit covers one zonal or Autopilot cluster per billing account) |
| 1 x e2-small Spot VM | about $0.01 |
| 30 GB standard persistent disk | well under $0.01 |
| Bucket with one small object | negligible |
| **Total** | **about $0.11 per hour, or about $0.01 with the free tier credit** |

One hour is plenty. **Always run `./teardown.sh`.**

## What it builds

`infra/` (Terraform, everything labelled `course=platform-engineering`): a zonal Standard
cluster on the REGULAR channel with Workload Identity Federation on, one Spot node with a
least-privilege node service account and `GKE_METADATA`, a bucket with `hello.txt`, and a
`reader` Google service account with `roles/storage.objectViewer` on the bucket. `setup.sh`
then deploys a `reader` workload (namespace `wi-lab`) whose KSA is annotated to impersonate
that GSA. **One link of the chain is broken.**

The Terraform is deliberately one flat root module so the whole chain is readable in one
place. In a real estate it would be split as in 08 [l02](../../../../../08-terraform/l02-module-design/)
(a cluster module, a workload-identity module called once per workload) and run per region as in
[l08](../../../../../08-terraform/l08-advanced-providers/).

## Run it

```bash
export TF_VAR_project_id=YOUR_SANDBOX_PROJECT   # a project you can delete things in
./setup.sh
export KUBECONFIG=$PWD/.kubeconfig
kubectl -n wi-lab exec deploy/reader -- gcloud storage cat gs://BUCKET/hello.txt   # fails
```

Walk the chain from the lesson with real commands (`gcloud container clusters describe`,
`node-pools describe`, `kubectl get sa -o yaml`, `gcloud iam service-accounts
get-iam-policy`, `gcloud storage buckets get-iam-policy`). Fix it, ideally in `infra/` and
re-applied, so the code matches reality. `./verify.sh` passes when the pod reads the object
as the reader GSA. Mind IAM propagation (up to a few minutes) before deciding a fix didn't work.

Then, for practice, break a different link yourself (move the workload to the `default`
service account, or switch the node pool to `GCE_METADATA`) and see what each looks like
from inside the pod.

## Clean up

```bash
./teardown.sh     # terraform destroy, then lists anything labelled course=platform-engineering
```

Needs: Terraform 1.9+, the Google Cloud CLI (logged in, with application-default
credentials) and its `gke-gcloud-auth-plugin` component, kubectl, and a project where you can create clusters, buckets and service
accounts.
