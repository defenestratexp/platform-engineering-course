# l05 challenge: the EKS on-call queue

**Type:** break/fix and planning, offline. **Time:** 90-120 minutes. **Needs:** Python 3 (for
`verify.sh`); `jq` if you like. No cloud account, no cluster, no spend.

## The queue

Eighteen tickets and one upgrade plan from a quarter of EKS on-call. Each ticket has a
directory under `scenarios/` with the JSON and YAML you would collect while working it, as
`aws`, `kubectl` and `eksctl` print it (trimmed to the fields that matter, with the command
that produced it in `_command` or a leading comment).

```
scenarios/
  instance-types.json        ENI and IPv4 limits per instance type (describe-instance-types)
  trunking-limits.json       branch network interfaces per type (security groups for pods)
  N01 ... N05/               max pods per node, and what happens past it
  I01 ... I03/               will this scale-out fit in the subnets?
  A01 ... A04/               an engineer or a pipeline can't use the cluster
  K01 ... K06/               Karpenter: nodes that won't consolidate, or the wrong capacity type
  U01/                       a cluster in extended support that must reach 1.33
```

Every `ticket.json` says what it asks for in `answer_keys`. Write one line per scenario in
`work/answers.txt`:

```text
N01 current=... prefix=...
I01 per_node=... subnet=... short=...
A01 code=...
K01 pool=... code=...
```

## The rules of arithmetic

Real clusters have more moving parts than any formula; these are the models the answers use.
They match the lesson and AWS's documented behaviour closely enough to plan with.

**Max pods per node** (VPC CNI, IPv4):

- `usable ENIs` = the instance type's maximum ENIs, minus 1 when custom networking is on
  (`AWS_VPC_K8S_CNI_CUSTOM_NETWORK_CFG=true`: the primary ENI no longer hosts pods).
- Secondary-IP mode: `usable ENIs × (IPv4 addresses per ENI − 1) + 2`.
- Prefix mode (`ENABLE_PREFIX_DELEGATION=true`, Nitro instances only): `usable ENIs ×
  (IPv4 addresses per ENI − 1) × 16 + 2`, capped at **110** for instance types with fewer than
  30 vCPUs and **250** from 30 vCPUs up (AWS's recommended maximums). On a non-Nitro type the
  setting does nothing, so the number doesn't change.
- `+ 2` is the host-network pods (aws-node and kube-proxy). Other host-network pods use no
  pod IP either.
- Security groups for pods: each pod matched by a SecurityGroupPolicy needs a **branch
  network interface**; a node offers `BranchInterface` of them (`trunking-limits.json`),
  minus those already in use. Such a pod that can't get one stays **Pending**.

**Subnet addresses per node** (secondary-IP mode). `p` is the number of pods on the node that
need a pod IP, `E` the type's max ENIs, `A` its IPv4 addresses per ENI:

- Warm-ENI mode (the default: `WARM_ENI_TARGET=1`, `WARM_IP_TARGET` and
  `MINIMUM_IP_TARGET` unset): the node keeps a whole ENI of free addresses spare.
  `ENIs = min(E, ceil(p / (A − 1)) + WARM_ENI_TARGET)`, at least 1. Each attached ENI holds
  `A` subnet addresses (its own primary address plus every secondary).
- Warm-IP mode (`WARM_IP_TARGET` or `MINIMUM_IP_TARGET` set): the node holds
  `S = min(E × (A − 1), max(p + WARM_IP_TARGET, MINIMUM_IP_TARGET))` secondary addresses on
  `ENIs = max(1, ceil(S / (A − 1)))` ENIs, so `S + ENIs` subnet addresses.
- `AvailableIpAddressCount` in `describe-subnets` already accounts for everything attached
  today. "Shortfall" is addresses needed minus addresses available, in one subnet.

**Prefix mode:** a node holds `ceil(p / 16) + WARM_PREFIX_TARGET` prefixes (capped at
`E × (A − 1)`). Every prefix is one free, aligned `/28` block of the subnet; scattered free
addresses don't help. Each ENI also takes one individual address.

## The codes

**Access (A):** walk the chain from the caller to the decision, and name the **first** broken
link.

| Code | What's wrong |
|---|---|
| `AUTH_MODE` | the mapping exists, but in the mechanism the cluster's `authenticationMode` doesn't read |
| `NO_ENTRY_FOR_PRINCIPAL` | the IAM principal the caller actually is has no access entry (or `aws-auth` mapping) |
| `RBAC_GROUP_MISMATCH` | the entry's Kubernetes groups and the RBAC binding's subjects don't match |
| `NO_RBAC_BINDING` | the identity and groups are right, but nothing binds them to a role |
| `POLICY_SCOPE` | an access policy grants the right verbs, but not in this namespace |
| `POLICY_TOO_NARROW` | an access policy covers the namespace, but its permissions don't include the action |

**Karpenter (K):** `pool` is the NodePool at fault, or whose nodes are affected when the cause
is a workload.

| Code | What's wrong |
|---|---|
| `WHEN_EMPTY` | the pool only consolidates empty nodes |
| `CONSOLIDATE_NEVER` | `consolidateAfter: Never` turns consolidation off |
| `BUDGET_BLOCKS` | a disruption budget allows zero nodes for this kind of disruption |
| `DO_NOT_DISRUPT` | pods on the nodes opt out of voluntary disruption |
| `PDB_BLOCKS` | a PodDisruptionBudget allows no evictions |
| `SPOT_ALLOWED` | a workload that must not be interrupted can land on Spot from this pool |
| `SPOT_MISSING` | a workload meant for Spot can only get on-demand from this pool |
| `LIMITS_REACHED` | the pool's `limits` stop it launching more capacity |

## The upgrade plan (U01)

Read `scenarios/U01/` and write `work/upgrade-plan.json`: every step, in order, from where
the cluster is to the target in `ticket.json`.

```json
{"steps": [
  {"action": "resolve-insight", "id": "INSIGHT_ID"},
  {"action": "update-addon", "addon": "NAME", "version": "VERSION"},
  {"action": "update-nodegroup", "nodegroup": "NAME", "version": "1.NN"},
  {"action": "update-cluster", "version": "1.NN"}
]}
```

The rules `verify.sh` plays your plan against:

- `update-cluster` moves the control plane **one minor version**. It is refused while an
  upgrade insight that isn't `PASSING` is open for that version or an earlier one, or while any
  installed add-on version isn't compatible with the new version. After it, no node group
  may be more than `maxNodeSkew` minors behind (team policy in `ticket.json`).
- `update-addon` installs a version listed in `addon-versions.json` that is compatible with
  the **running** control plane.
- `update-nodegroup` updates a managed node group to the control plane's current version (that
  is what a managed node group version update does).
- `resolve-insight` stands for fixing what the insight found (here, moving clients off a
  removed API) so that it passes.
- At the end: control plane and every node group on the target, every add-on compatible with
  the target.

Any plan that follows the rules passes; there is more than one.

## Setup

```bash
./setup.sh      # copies the templates to work/answers.txt and work/upgrade-plan.json
```

## Done when

`./verify.sh` prints PASS. For the tickets it reports how many are wrong per area, never
which. For the plan it names the first step that breaks a rule.

## Rules

- Work every ticket in `MY-NOTES.md` first: the numbers with the formula filled in, or the
  chain with the file and field that proves each link. Don't guess-and-check against
  `verify.sh`.
- Don't edit `scenarios/` or `verify.sh`.
- Optional: write the arithmetic as a small program (Go or Python) in `work/` that reads a
  scenario directory and prints the answer line. If it gets every N and I scenario right, keep
  it; it's the start of a capacity-planning tool.

## Clean up

```bash
./teardown.sh   # removes work/
```
