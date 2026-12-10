# Design: regional image mirror

Author: [you] · Status: draft for review · Reviewers: [who]

Replace every TODO. Keep the headings; `verify.sh` finds sections by them.

## 1. Context and requirements

TODO: one paragraph: the problem, who has it, and what changes for them when this ships.

### Functional

- TODO
- TODO
- TODO

### Non-functional

- TODO
- TODO
- TODO

## 2. Constraints

- TODO (things you can't change: budget, existing tools, compliance, team size, timelines)
- TODO
- TODO

## 3. SLOs

```yaml
slos:
  - name: TODO
    sli: TODO            # what is measured, good events / valid events
    objective: 0         # percent, e.g. 99.9
    window_days: 0
  - name: TODO
    sli: TODO
    objective: 0
    window_days: 0
```

## 4. Capacity

TODO: the arithmetic, in a sentence or two per number.

```yaml
capacity:
  total_nodes: 0
  peak_pulls_per_second: 0
  peak_fleet_gbps: 0
  peak_region_gbps: 0
  mirror_replicas_per_region: 0
  upstream_gb_per_hour_peak: 0
  storage_tb_per_region: 0
  error_budget_minutes: 0
```

## 5. Architecture

TODO: the components, where they run, how a pull flows on the happy path and on a miss,
and how the node is configured to use the mirror. A diagram in text is fine.

## 6. Failure modes

| Failure | Blast radius | Detection | Mitigation |
|---|---|---|---|
| TODO | TODO | TODO | TODO |

## 7. Trade-offs

| Decision | Chosen | Alternative | Why |
|---|---|---|---|
| TODO | TODO | TODO | TODO |

## 8. Migration plan

### Phase 1: TODO

- Scope: TODO
- Exit criteria: TODO
- Rollback: TODO

## 9. Open questions

- TODO
