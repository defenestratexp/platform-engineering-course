# l03 challenge: the network review

**Type:** design and diagnosis, graded offline. **Time:** 2-3 hours. **Needs:** Python 3
(for `verify.sh`; do the reasoning by hand).

## The ticket

From the platform lead, before the quarterly network review:

> Three things for Thursday. (1) Security wants to know which of these sixteen connections in
> `shop-vpc` actually work today and which rule decides each one; two incidents last quarter
> came from people reading the firewall wrong. (2) We need ranges for three new GKE clusters
> out of the /13 the network team gave us, without touching anything already in use. (3) Data
> governance sent twelve API calls they expect the VPC-SC perimeters to block or allow; tell
> them what actually happens.

## Setup

```bash
./setup.sh      # copies the three answer templates to work/
```

| Input | What it is |
|---|---|
| `net/firewall.json` | the hierarchy, the Shared VPC `shop-vpc` (host project `platform-net`), its subnets and instances, the org and folder firewall policies, and the VPC firewall rules |
| `net/flows.json` | 16 new connections to decide |
| `net/ipam.json` | the allocation, the ranges in use, three clusters' requirements and the planning rules |
| `net/vpcsc.json` | the access policy: one access level, two perimeters, their restricted services and rules |
| `net/api-calls.json` | 12 API calls to decide |

There is no simulator for this one: the point is that you can do it on paper.

## Part A: `work/firewall.json`

For each flow, `{"decision": "allow" | "deny", "rule": "NAME"}`, where `NAME` is the rule that
decided it:

- the `name` of a hierarchical policy rule or a VPC firewall rule;
- `implied-deny-ingress` or `implied-allow-egress` when no rule matched;
- `metadata-server` for traffic that is always allowed to `169.254.169.254`.

Which rule to name: the connection needs the source's egress and the destination's ingress.
If the egress side denies it, name that rule. If the destination is outside the VPC (internet,
Google API VIP), name the egress rule. Otherwise name the rule that decided ingress at the
destination. Evaluate as the lesson describes: org policy, then folder policies, by priority,
then the VPC rules (lowest number wins, deny wins ties), then the implied rules. Disabled
rules don't exist. Remember which project the network lives in.

## Part B: `work/ipplan.json`

For each cluster, the `nodes` (primary), `pods` and `services` (secondary) ranges and a `/28`
`control_plane` range, as CIDRs. The rules are in `net/ipam.json`; any plan that satisfies
all of them passes. Sizing is [06 l07](../../../06-kubernetes-networking/l07-cloud-networking/)'s.

## Part C: `work/vpcsc.json`

For each call, `{"decision": "allow"}` or `{"decision": "deny", "direction": "ingress" | "egress"}`.
This is a model of VPC-SC with these rules:

- Only restricted services are checked. A call is inside a perimeter when its `source` is
  `vpc:PROJECT` for a project in that perimeter; an internet IP is outside every perimeter.
- **Ingress**: a call into a perimeter from outside it needs a matching access level (IP
  sources only) or a matching ingress rule (identity, service, target project).
- **Egress**: a call that touches a project outside the perimeter, whether made from inside or
  reading data inside, needs a matching egress rule. Access levels never allow egress.
- Order: egress from the caller's own perimeter, then ingress into each perimeter the call
  touches, then egress from those perimeters. The first check that fails is the answer.

`verify.sh` reports how many calls are right, not which.

## Done when

`./verify.sh` prints PASS: all flows right with the right rule, a valid IP plan, all calls
right.

## Rules

- No AI assistance. The lesson and the GCP docs are your references.
- In `MY-NOTES.md`, write the evaluation path for at least the flows you got wrong first, and
  your IP plan's arithmetic (block per node, nodes per range).
- Don't edit `verify.sh`, `answers.dat` or `net/`.

## Clean up

```bash
./teardown.sh        # removes work/
```
