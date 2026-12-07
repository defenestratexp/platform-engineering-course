# l04 challenge: roll checkout out across the fleet

**Type:** break/fix (the ApplicationSet) and build to a contract (the fleet plan), offline.
**Time:** 60-90 minutes. **Needs:** Python 3 with the `yaml` module. No cluster, no cloud
account.

## The ticket

> **PLAT-5307** · checkout: one ApplicationSet for the whole fleet, and the failover plan
>
> We're replacing seven hand-made Argo CD Applications for checkout with one ApplicationSet.
> Someone started it (`work/applicationset.yaml`); it has never been applied. Requirements:
>
> 1. One Application per **staging and prod** cluster, and nowhere else (not the sandbox, not
>    the Argo CD management cluster itself). Each deploys that cluster's overlay,
>    `apps/checkout/overlays/<env>/<region>`, into namespace `checkout` **on that cluster**.
> 2. Progressive rollout with `RollingSync`: step 1 is every **staging** cluster; step 2 is a
>    single prod **canary**, the prod cluster with the **lowest peak traffic** (least
>    customer impact if the release is bad); then the rest of prod. Every Application must be
>    in exactly one step.
>
> Also fill in `work/fleet-plan.json` for the DR review:
>
> - `failover`: for each prod cluster, the cluster its traffic moves to if its region is lost.
>   It must respect the data-residency sign-off and be able to absorb the lost cluster's
>   peak on top of its own peak, within its current maximum.
> - `spot_eligible_pools`: the node pools that may run on Spot VMs. A pool qualifies only if
>   everything on it tolerates a node disappearing with about 30 seconds' notice without
>   customer impact or data loss, and no policy forbids it.
> - `commit_vcpus`: how many vCPUs to cover with a one-year committed use discount. Team rule:
>   commit only to what has been in use **every hour** of the last 90 days; Spot and
>   autoscaling cover the rest.

Facts are in `fleet.json`: the Argo CD cluster secrets (names, servers, labels), the config
repository's paths, traffic and capacity per prod cluster, the residency rules, the node pools
and the on-demand vCPU usage.

## Done when

`./verify.sh` prints PASS. It renders your ApplicationSet against the clusters in
`fleet.json` the way the ApplicationSet controller's cluster generator would (label selector,
Go templates, `missingkey=error`), then checks the generated Applications (which clusters,
names, destinations, paths) and which RollingSync step each lands in. Then it checks the
fleet plan. Problems are reported as consequences ("names collide", "deploys to a different
cluster"), not as fixes.

The template model understands `{{.name}}`, `{{.server}}`, `{{.metadata.labels.KEY}}`,
`{{index .metadata.labels "KEY"}}` and `{{.values.KEY}}`, which is all this needs.

## Rules

- Keep one clusters generator, `goTemplate: true` and `missingkey=error`, and keep the
  Applications' `project: checkout` and `targetRevision: main`.
- You may add labels to the Application template; RollingSync steps select Applications by
  their labels (`matchExpressions` only).
- Don't edit `fleet.json`, `starter/` or `verify.sh`.
- Fill in `MY-NOTES.md`, including what you'd check in Argo CD after applying this for real.

## Clean up

```bash
./teardown.sh     # removes work/
```
