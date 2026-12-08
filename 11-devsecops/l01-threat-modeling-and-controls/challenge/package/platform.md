# Platform description: "Harbor" shared GKE platform (assessment scope)

This is the system description the assessor works from. It is fictional; every name,
range and account is a placeholder.

## Mission and data

Harbor is the internal platform that runs case-management services for a federal agency
customer. The services store and process **Controlled Unclassified Information (CUI)**, so
the system is categorised **FedRAMP Moderate** and is also authorised by the customer for
**DoD Impact Level 4**. Everything in scope runs in one Google Cloud folder created under
Assured Workloads, in US regions only.

## Components (use these names exactly in your STRIDE table)

| Component | What it is | Owner |
|---|---|---|
| `ci-runner` | Ephemeral CI runners that build, test, scan and sign images. They authenticate to Google Cloud with Workload Identity Federation (no stored keys). | Platform team |
| `artifact-registry` | Artifact Registry repositories holding every image that may run. Images are scanned on push and continuously by Artifact Analysis. | Platform team |
| `gke-control-plane` | Two private GKE Standard clusters (`prod-us-east4`, `dev-us-east4`): private nodes, private control-plane endpoint, authorised networks for the admin subnet only. | Platform team (Google operates the control plane) |
| `argocd` | Argo CD in the `argocd` namespace of each cluster. Syncs tenant namespaces from the `deploy-config` Git repository. The only path for changes to tenant workloads. | Platform team |
| `tenant-workload` | Tenant application pods in namespaces named `tenant-*`. Four tenant teams today. | Tenant teams |
| `cloud-storage` | Cloud Storage buckets holding case exports and attachments (CUI). | Tenant teams, platform-provisioned |
| `audit-log-pipeline` | An aggregated log sink at folder level sending audit logs to a locked log bucket in a separate logging project. | Security team |
| `kms` | Cloud KMS key rings with customer-managed encryption keys (CMEK) for GKE Secrets, disks and buckets. | Security team |

## Main data flows

1. A developer merges to an application repo. `ci-runner` builds the image, scans it,
   signs an attestation and pushes it to `artifact-registry`.
2. `ci-runner` opens a pull request on `deploy-config` with the new image digest. Two
   approvals are required to merge.
3. `argocd` sees the merge and syncs the tenant namespace on `gke-control-plane`.
   Binary Authorization checks the attestation at admission.
4. `tenant-workload` pods read and write CUI in `cloud-storage`, using Workload Identity.
5. Every Google Cloud API call and every Kubernetes API call is written to Cloud Audit
   Logs and routed by `audit-log-pipeline`.
6. Users reach tenant services through an external Application Load Balancer and the
   Gateway API; there is a service mesh inside the cluster.

## Trust boundaries

- The internet ↔ the load balancer.
- CI (runs code from any developer branch) ↔ Google Cloud APIs.
- The platform namespaces (`argocd`, `kube-system`, `gke-*`) ↔ tenant namespaces.
- One tenant namespace ↔ another.
- The application project ↔ the logging project.

## Evidence

Evidence was collected on **2026-11-15** and is in `evidence/`. Each file starts with a
comment line giving its evidence ID (`EV-01` ... `EV-16`) and how it was collected.
