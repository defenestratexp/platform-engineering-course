# Anti-pattern taxonomy

Use these IDs in `findings`. Each entry says what the anti-pattern is and what evidence of
it usually looks like. Not every one is present in this pack.

| ID | Name | What it is | Typical evidence |
|---|---|---|---|
| AP-01 | Distributed monolith | Services split into separate deployables that still cannot change or deploy independently | lockstep releases, a fixed deploy order, one change needing several services released together |
| AP-02 | Shared database | Several services read and write the same tables, so the schema is a hidden contract between them | the same database or schema in several services' config, cross-service migrations |
| AP-03 | Lift and shift | Workloads moved to the cloud unchanged, keeping data-centre limits and running by hand what the provider offers managed | self-managed databases on VMs, sticky sessions, state on local disk, no plan to replatform |
| AP-04 | Observability as an afterthought | Telemetry added late or partially, so incidents are found by users and can't be traced across services | no tracing or correlation IDs, debug logging everywhere, incidents first reported by customers, no SLOs |
| AP-05 | Ticket-ops platform | The "platform" is a queue: routine needs are met by platform engineers doing manual steps on request | ticket SLAs for namespaces, databases or DNS; runbooks a platform engineer follows per request |
| AP-06 | Over-abstracted platform | A platform API that hides everything and offers no way out, so every unusual need becomes a platform feature request | a custom DSL replacing Kubernetes entirely, no escape hatch, teams forking the platform |
| AP-07 | Build it and they will come | Capabilities built without user research or adoption data | no surveys, no usage measures, features nobody asked for |
| AP-08 | Security as an afterthought | Controls bolted on late; long-lived credentials and plaintext secrets in delivery paths | service account keys, passwords in manifests, privileged containers, a pen test as the only control |
| AP-09 | Cost blindness | Nobody can say what a team's workloads cost, and nothing pushes requests towards usage | missing ownership labels or tags, no budgets or showback, requests far above use |
| AP-10 | Approval gates everywhere | Manual approvals on every change, beyond what any control requires | a change board for all deploys, multi-day approval waits |
| AP-11 | Untested recovery | Backups exist but restores and failover have never been exercised | no restore tests, single-zone resources, recovery times unknown |
| AP-12 | Configuration drift | Production changed by hand and code told to ignore it, so the repository no longer describes reality | kubectl edit in production, IaC `ignore_changes` on broad attributes, hand-made hotfixes |
| AP-13 | Retry storms | Clients with no timeouts and unbounded retries, so one slow dependency takes down its callers | no client timeouts, retries without backoff or limits |
| AP-14 | Heavyweight default | One heavyweight tool forced onto every need regardless of size | a large message bus or cluster for trivial workloads |
| AP-15 | Production data in lower environments | Real user data copied into dev, test or staging | snapshot copies from prod to staging, "anonymised" dumps |
| AP-16 | Knowledge outsourcing | Critical systems understood and changed only by contractors | consultants owning core components, no internal owner, no handover |
