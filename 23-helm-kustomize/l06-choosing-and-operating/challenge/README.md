# l06 challenge: orders 2.0 won't go out

**Type:** break/fix. **Time:** 45-75 minutes. **Needs:** k3d cluster `practice`
(`kubectl` context `k3d-practice`), Helm 3.14+ or 4.x, `jq`. Namespace `m23-l06`, release
`orders`, and one cluster-scoped CRD, `backuppolicies.ops.m23-l06.example.com` (labelled
`course=platform-engineering`, removed by `teardown.sh`).

## The ticket

> **ORD-388** · Priority: high
>
> Chart `orders` 2.0.0 (`chart/orders`) was approved in review last week and has failed
> every deploy attempt since. The PR description says:
>
> - BackupPolicy gets a `retentionDays` field (30 days); the CRD in `crds/` has it.
> - The chart now manages its own database Secret, so installs are self-contained.
> - Selector labels carry the app version, so old and new pods are easy to tell apart.
> - The Service is renamed `orders-api` to match the naming convention.
>
> Get 2.0 running today. Constraints from the service owner:
>
> - **No downtime.** Roll the existing Deployment; don't delete and recreate it.
> - **Upgrade in place.** Don't uninstall the release.
> - Payments and shipping call `http://orders.m23-l06`. That address must keep working.
> - The database password is managed by the platform's secret sync (Secret `orders-db`).
>   It must not end up in Git, in values, or in a Helm release record.

## Setup

```bash
./setup.sh
```

It installs `orders` 1.0.0 (from `released/orders-1.0.0`, the chart as shipped last quarter;
leave it alone) with the secret sync's `orders-db` Secret, and records the Deployment's
identity in `.state/`.

## Done when

`./verify.sh` prints PASS. It checks that release `orders` is `deployed` on chart
`orders-2.0.0` with its original revision 1 in the history; that the Deployment is the
same object as before and rolled out; that `http://orders.m23-l06` serves `orders 2.0`;
that the live BackupPolicy `orders-nightly` has `retentionDays: 30`; and that pods get
the password from `orders-db` while no release record contains it.

## Rules

- No AI assistance. `helm upgrade --dry-run`, `helm get manifest`, `helm history`,
  `kubectl get -o yaml` and the Helm docs on CRDs and upgrades are what you need.
- Change `chart/orders`, and run whatever `helm` and `kubectl` commands you'd be willing to
  run against production. Write each one down in `MY-NOTES.md`, with why it's safe.
- Don't touch `released/` or the `orders-db` Secret.
- If you make a mess: `./teardown.sh && ./setup.sh` gives you the starting state again.

## Clean up

```bash
./teardown.sh
```
