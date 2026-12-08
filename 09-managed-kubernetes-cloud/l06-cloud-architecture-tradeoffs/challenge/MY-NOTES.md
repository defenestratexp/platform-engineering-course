# l06 notes

## Every option, per workload

| Workload | Strategy | Region | Standby vCPU | Compute | Storage | Transfer | Total | RTO | RPO | Qualifies? |
|---|---|---|---|---|---|---|---|---|---|---|

## Network, per workload

| Workload | Peering (works? cost) | Transit hub (works? cost) | Private endpoint (works? cost) | Choice |
|---|---|---|---|---|

## The over-budget workload: what I'd put in front of the review

(Options: raise the budget, relax the RTO/RPO with the business owner, or change the design.
Which would I argue for, and why?)

## In my own words

- Which requirement eliminated backup and restore for each workload where it was eliminated?
- What would the RPO of "pilot light" really be in production, and what sets it?
- Why does the cheapest DR region differ from the cheapest region overall in some cases?
- What does none of these strategies protect against? (Think: bad deploys, deleted data.)
- How would I find out the real RTO and RPO (RTA and RPA) of the chosen design?
