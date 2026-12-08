# SLO policy (sample)

- Every service has an availability objective and a p99 latency objective over a
  rolling window (28 days unless stated).
- Error budget = 100% - availability objective. Budget remaining = 1 - (observed
  unavailability / budget). Below 0 means the budget is spent.
- tier1 services with no budget remaining freeze feature deploys until it recovers;
  reliability work and rollbacks are always allowed.
- Changing an objective needs the owning team and the platform team to agree in a
  reviewed change to the catalog. No tool changes objectives.
