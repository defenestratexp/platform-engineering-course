# l05 notes

## Max pods and subnet IPs: the arithmetic, per scenario

| ID | Instance type (E, A, vCPU) | CNI mode and settings | Formula with numbers | Answer |
|---|---|---|---|---|

## Access: the chain, per scenario

| ID | Who the caller really is | Auth mode | Entry / mapping | Groups or policy | RBAC | First broken link |
|---|---|---|---|---|---|---|

## Karpenter: what I checked, in order, per scenario

| ID | Pool | Evidence (file: field) | Code | The fix I'd make |
|---|---|---|---|---|

## The upgrade plan: why each step is where it is

## In my own words

- Why does the warm pool make a scale-out need more addresses than it has pods?
- I03 had 236 free addresses and still didn't fit. Why, and what would I do about it?
- What does an access entry decide, and what does RBAC decide? Where do access policies sit?
- Why can't a managed node group be upgraded ahead of the control plane, and why can't the
  control plane go two minors at once?
- What would I watch after enabling consolidation on a pool that never had it?
