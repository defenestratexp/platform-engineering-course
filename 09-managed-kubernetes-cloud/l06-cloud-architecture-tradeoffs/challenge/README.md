# l06 challenge: the DR and connectivity review

**Type:** build to a contract (architecture decision records), offline. **Time:** 60-90
minutes. **Needs:** Python 3 with the `yaml` module. No cloud account.

## The ticket

> **ARCH-212** · DR and network decisions for the five tier-1 workloads
>
> The resilience review is in three weeks. For each workload in `inputs/requirements.json`,
> write an ADR in `work/decisions.yaml` that picks:
>
> 1. a **DR strategy and DR region**: the cheapest combination that meets the signed-off RTO
>    and RPO without breaking data residency, with its monthly cost, the RTO and RPO it
>    achieves, and whether it fits the workload's DR budget. If the cheapest option that meets
>    the requirements is over budget, say so (`within_budget: false`) and explain in the ADR
>    what has to give; don't pick something that misses the requirements to stay in budget.
> 2. a **network topology** for the workload's VPCs: the cheapest option that can provide
>    the connectivity it needs, with its monthly cost.
>
> Prices are in `inputs/price-sheet.json` (fictional numbers; the review cares about the
> method). The DR strategies, as our platform builds them, are in `inputs/strategies.json`;
> regions and their jurisdictions in `inputs/regions.json`.

## The model

**DR cost per month**, for strategy `s` in DR region `r`, rounded to the cent at the end:

```
app_vcpu     = ceil(peak_rps / rps_per_vcpu)                     the primary's app tier
standby_vcpu = ceil(app_vcpu × s.standby_app_fraction) + db_vcpu × s.standby_db_fraction
compute      = standby_vcpu × vcpu_hour[r] × hours_per_month
storage      = data_gb × backup_storage_gb_month[r]   if s.storage is "backup"
               data_gb × replica_storage_gb_month[r]  if s.storage is "replica"
transfer     = change_gb_per_day × days_per_month × inter_region_transfer_gb[primary_region]
monthly_cost = compute + storage + transfer
```

**RTO and RPO** come from `strategies.json`: fixed minutes for most strategies; for backup and
restore, `provision_minutes + ceil(data_gb / restore_gb_per_minute)`.

**A DR region** must not be the primary region, and its jurisdiction must be in the workload's
`residency` list.

**Network topology** for a workload's `vpcs` (from `network` in its requirements):

| Choice | Works only if | Monthly cost |
|---|---|---|
| `peering` | no transitive routing needed, no overlapping CIDRs, and a full mesh of `vpcs × (vpcs − 1) / 2` links is within `max_mesh_links` | `gb_month × per_gb` |
| `transit_hub` | no overlapping CIDRs | `vpcs × attachment_hour × hours_per_month + gb_month × per_gb` |
| `private_endpoint` | the traffic is one-way consumption of one service (`one_way_service`) and nothing needs transitive routing | `(vpcs − 1) × azs × endpoint_hour × hours_per_month + gb_month × per_gb` |

## What goes in `work/decisions.yaml`

One entry per workload (the template has them all):

```yaml
decisions:
  - workload: NAME
    adr:
      id: ADR-001
      title: ...
      status: proposed            # or accepted
      context: ...                # the requirements and constraints, in sentences
      decision: ...               # what you chose, with the numbers
      consequences: ...           # cost, risk, what must happen next (drills, sign-offs)
      alternatives:               # at least one other DR strategy, and why not
        - option: STRATEGY
          rejected_because: ...
    dr:
      strategy: STRATEGY
      region: REGION
      monthly_cost: 123.45
      rto_minutes: 15
      rpo_minutes: 1
      within_budget: true
    network:
      choice: peering
      monthly_cost: 12.34
```

## Done when

`./verify.sh` prints PASS. It recomputes every option from the inputs with the model above
and checks, per workload: the DR choice is the cheapest that meets RTO, RPO and residency; the
stated cost, RTO, RPO and budget flag match your choice; the network choice is the cheapest
that works and its cost matches; and the ADR fields are filled in with real sentences. It
names the workload and what doesn't hold, not the right answer.

## Rules

- Work the numbers in `MY-NOTES.md` first: a table of every strategy and allowed region per
  workload, with cost, RTO, RPO and whether it qualifies. The cheapest row that qualifies is
  the answer; the others are your alternatives.
- Write the ADR text yourself, for a reader who wasn't in the room: why this, what it costs,
  what it doesn't protect against.
- Don't edit `inputs/`, `starter/` or `verify.sh`.
- Optional: write the calculator (Go or Python) in `work/`. When it reproduces your table,
  change a price and see which decisions flip.

## Clean up

```bash
./teardown.sh   # removes work/
```
