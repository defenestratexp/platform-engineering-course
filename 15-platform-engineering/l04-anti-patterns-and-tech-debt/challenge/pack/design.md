# Kestrel platform: design overview (v3)

Status: approved by the architecture review board, 2026-06-02.
Owner: platform team. Reviewers: security, finance, the three product teams.

## 1. Purpose

Kestrel runs the order-to-delivery services for Example Logistics: orders, billing and
shipping, plus the data team's reporting jobs. It moved from the data centre to Google
Cloud in 2025. Production runs on a regional GKE cluster in us-east4, spread over three
zones; staging is a second, smaller regional cluster in the same project.

## 2. Services

| Service | Team | Talks to | Data |
|---|---|---|---|
| orders-api | orders | billing-api, shipping-api (sync HTTP) | `core` database, schema `public` |
| billing-api | billing | orders-api (sync HTTP) | `core` database, schema `public` |
| shipping-api | shipping | orders-api, billing-api (sync HTTP) | `core` database, schema `public` |
| report-jobs | data | none | reads `core` replica |

All three APIs use the one Cloud SQL Postgres instance `core`. Billing writes invoice rows
directly into the `orders` table's `invoice_id` column, and shipping updates
`orders.status` when a parcel is handed over, because that was how the old monolith did it.
Every schema change is a single migration in the orders repository.

## 3. Releases

Because the services share tables, a release is a coordinated "train" every second
Thursday. The order is fixed: run the migration, deploy orders-api, then billing-api,
then shipping-api, using sync waves 0-3 in the `kestrel-release` Argo CD application. A
service cannot be released on its own; a fix to shipping waits for the next train unless
all three teams agree to an extra one.

Changes reach production through pull requests in the GitOps repository. A pull request
needs one approving review and green checks; Argo CD syncs the merge. The merge record
is the change record for FedRAMP CM-3, so there is no separate change board.

## 4. Onboarding and requests

New teams request a namespace by opening a PLAT ticket. A platform engineer follows the
runbook in `ops/runbook-namespace.md`: create the namespace by hand, copy RBAC from a
similar team, add the quota and labels, and reply on the ticket. The target is five working
days. Databases, DNS names and certificates are requested the same way; last quarter the
platform team handled 212 such tickets.

Teams that need something the standard Deployment pattern doesn't cover write their own
manifests in their own Argo CD application; the platform's admission policies still apply
to them, and the platform team reviews the first one.

## 5. Observability

Each service logs to stdout; GKE ships logs to Cloud Logging. To make debugging easier,
all services log at DEBUG in production. There is no distributed tracing and no
request or correlation ID between services yet; it is on the wish list. Alerting is on CPU
and pod restarts. There are no SLOs. Most incidents last quarter were first reported by
customers to the support desk (see `metrics/incidents.csv`).

## 6. Reliability

`core` is a regional (high-availability) Cloud SQL instance with automated backups and
point-in-time recovery. Every quarter the platform team restores the latest backup into a
scratch instance and times it; the last three restores took 38, 41 and 36 minutes against
an RTO of 2 hours (records in `ops/restore-tests.md`).

Service clients use a 2-second timeout and at most two retries with jittered exponential
backoff, set in the shared HTTP client library.

## 7. Security

CI builds images in Cloud Build, scans them, and Argo CD deploys them. The CI system that
pushes to the registry runs outside Google Cloud and authenticates with a JSON key for the
`ci-pusher` service account, stored as a CI secret since 2025 and never rotated. Database
passwords are set as environment variables in the Deployments for now; moving them to
Secret Manager is planned "after launch". An external pen test runs once a year before
the FedRAMP assessment.

## 8. Data

The data team's nightly reports read a replica of `core`. Staging is refreshed every
Sunday from the latest production backup so that testers see realistic orders; the
`refresh-staging` job in `terraform/staging.tf` does this.

## 9. Cost

The platform is billed to one cost centre. Namespaces carry a team label where the team
remembered to ask for one. There are no budgets or per-team cost reports yet; finance
receives the monthly invoice total. Workload requests were set during the migration and
have not been revisited.

## 10. Platform adoption

The platform team runs a quarterly developer survey (response rate 61% last quarter) and
publishes an adoption dashboard: share of services on the standard pipeline, and time from
a new repository to its first production deploy.

## 11. Messaging

Order events go to Pub/Sub topics, one per event type; consumers use push subscriptions.
There is no self-managed message broker.

## 12. Ownership

All components are owned by employees. The 2025 migration used a consultancy for six
months, paired with the platform team; their runbooks and decisions were handed over and
are in the platform repository.

## 13. Hotfixes

When a fix cannot wait for the train, the on-call engineer applies it directly in the
production cluster and opens a ticket to backport it to the GitOps repository. The log of
these is in `ops/hotfix-log.md`.
