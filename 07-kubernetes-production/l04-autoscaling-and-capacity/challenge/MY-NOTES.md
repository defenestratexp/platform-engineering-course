# l04 notes

## Why the HPA said `<unknown>`, and what it needs to compute utilization

## The thrashing: what in the HPA spec allowed it, and what I set instead
<!-- Write down the scale-up and scale-down behaviour you chose and the reasoning. -->

| Setting | Value | Why |
|---|---|---|

## ledger: QoS, priority and the budget
<!-- Why minAvailable: 100% blocked the drain. What maxUnavailable/minAvailable you chose. -->

## The priority ladder I built (ledger > api > batch), and what preemptionPolicy: Never changes

## The batch cap: how a quota can apply to one priority class only
<!-- What happens to a batch pod with no limits once the quota exists? -->

## Replica history from my passing run, and what I'd alert on in production

## How this interacts with a cluster autoscaler on a real cluster
