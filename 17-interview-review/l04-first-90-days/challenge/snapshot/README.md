# Larkspur platform

Larkspur runs the commerce services (orders, ledger, invoicing, storefront, notifier,
search) on two GKE clusters. Infrastructure is Terraform (`terraform/`), deployments are
Argo CD applications (`argocd/apps/`) pointing at Helm values in `apps/`. Alerts are
Prometheus rules (`monitoring/alerts/`); every alert should link a runbook in `runbooks/`.
Incident summaries for the last two quarters are in `incidents/`.

Owners are in `service-catalog.yaml`. On-call is a weekly rotation of the platform team.

## Conventions

- Every chart has a top-level `dependencies:` list in its values: the infrastructure the
  service needs, each `{kind, name}`, where `name` is the resource's name as created.
- Terraform module instances take a `name` argument: the name of what they create.
- Alerts carry `annotations.runbook_url`, a path relative to this directory.
