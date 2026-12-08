# Production hotfix log

| Date | Who | Change | Backported to Git? |
|---|---|---|---|
| 2026-07-09 | on-call (orders) | `kubectl -n orders-prod edit deploy orders-api`: memory limit 4Gi to 6Gi | no |
| 2026-07-30 | on-call (billing) | `kubectl -n billing-prod set env deploy/billing-api RETRY_INVOICE=true` | no |
| 2026-08-21 | on-call (shipping) | `kubectl -n shipping-prod scale deploy shipping-api --replicas=5` | yes, 2026-09-04 |
| 2026-09-12 | platform | node pool machine type changed to n2-highmem-8 in the console | no |
