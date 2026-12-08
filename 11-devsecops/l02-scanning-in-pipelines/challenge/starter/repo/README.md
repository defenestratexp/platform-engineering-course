# ledger-api

Records case-fee payments and exports a nightly ledger to Cloud Storage.

- `app/`: the service (Python standard library only).
- `Dockerfile`: the image.
- `deploy/`: Kubernetes manifests, synced by Argo CD.
- `infra/`: Terraform for the export bucket and the admin firewall rule.
- `security/waivers.json`: accepted exceptions to scanner findings (see the platform's
  waiver policy).
