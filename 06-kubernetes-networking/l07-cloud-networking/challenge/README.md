# m06-l07 challenge: the IP plan for three regions

**Type:** build to a contract (exact rules), plus a design review. **Time:** 60-90 minutes.
**Needs:** a text editor and `python3` (the grader uses it). No cloud account, no spend.
Optional: Go or bash if you write the planner as a tool.

## The ticket

> **NET-77** · Priority: medium
>
> We're standing up GKE in three regions next quarter. Networking has reserved
> `10.64.0.0/14` for the platform and listed the ranges we must never collide with. Please
> produce the node, pod, service and control-plane ranges for each regional cluster, sized
> for each cluster's maximum, and answer the design-review questions from the architecture
> board.

The requirements are in [`requirements.json`](requirements.json):

- `supernet`: every range you allocate must be inside it.
- `reserved`: ranges already in use by peered VPCs, on-prem networks and VPN pools. Nothing
  you allocate may overlap any of them.
- `regions`: for each cluster, `max_nodes`, `max_pods_per_node` and `services` (the number
  of Services, so the number of ClusterIPs).

## Part 1: the plan

Write [`plan.json`](plan.json): for every region, four CIDRs.

```json
{"regions": {"<region>": {"nodes": "a.b.c.d/N", "pods": "...", "services": "...", "control_plane": "..."}}}
```

The rules (GKE's, simplified where noted):

| Range | Rule |
|---|---|
| `nodes` (subnet primary range) | prefix between /9 and /29; `2^(32-N) - 4` must be at least `max_nodes` |
| `pods` (secondary range) | each node takes a block of the smallest power of two that is at least `2 x max_pods_per_node` addresses; the range must hold `max_nodes` such blocks; no smaller than a /24 |
| `services` (secondary range) | prefix between /16 and /28; at least `services` addresses (this exercise doesn't use the Google-managed range) |
| `control_plane` | exactly a /28 (the peering-based private control plane) |

And for every range: a valid network address (no host bits set, so `10.64.1.0/16` is
invalid), inside the supernet, overlapping **nothing** in `reserved` and **no other range in
the plan**, across all regions.

Ranges don't have to be the minimum size, but the supernet is not big enough for everything
to be generous. Placement matters: a block must start on a multiple of its own size.

## Part 1, optional: a planner tool

Instead of (or as well as) working it by hand, write a tool. If an executable `work/plan`
exists, `verify.sh` runs it as

```bash
cd work && ./plan <absolute-path-to-a-requirements-file>
```

which must print the plan JSON on stdout and exit 0. The grader runs it on
`requirements.json` and on every file in [`cases/`](cases/), and checks each plan it prints
with the same rules. It can be a bash or Python script, or a wrapper that runs your Go
program (`exec go run ./cmd/ipplan "$@"`). A tool that only works for `requirements.json`
fails. `plan.json` is graded either way, so generate it with your tool.

## Part 2: the design review

Answer in [`review.txt`](review.txt), one line per question: the ID, a space, the answer.
Numbers are plain integers. Codes are the words in capitals listed with each question.

| ID | Question | Answer as |
|---|---|---|
| R01 | A GKE Standard node pool has max pods per node 50. What is the prefix length of each node's pod block? | number (for `/25` write `25`) |
| R02 | A GKE pod secondary range is a `/18` and max pods per node is 110. How many nodes can the cluster have? | number |
| R03 | A GKE subnet's primary range is a `/26`. How many nodes does it hold? | number |
| R04 | EKS with the VPC CNI in secondary-IP mode (no prefix delegation), on an instance type with 3 ENIs and 10 IPv4 addresses per ENI. Default max pods per node? | number |
| R05 | With VPC CNI prefix delegation, how many IPv4 addresses does one delegated prefix contain? | number |
| R06 | A GKE Ingress uses container-native load balancing. Which IPv4 source range must a VPC firewall rule allow to the pods' serving port for health checks to pass? `A` 0.0.0.0/0, `B` 35.191.0.0/16, `C` 169.254.169.254/32, `D` the node subnet | `A`, `B`, `C` or `D` |
| R07 | An app on EKS Fargate is exposed by the AWS Load Balancer Controller through an ALB. Which target type must the target group use? | `IP` or `INSTANCE` |
| R08 | Private GKE nodes (no external IPs) must pull images from a public registry on the internet. Which component provides that outbound path? | `CLOUD_NAT`, `PSC`, `AUTHORIZED_NETWORKS` or `SHARED_VPC` |
| R09 | A central network team must own all subnets, routes and firewall rules, while each product team runs its GKE clusters in its own project. Which GCP feature? | `CLOUD_NAT`, `PSC`, `AUTHORIZED_NETWORKS` or `SHARED_VPC` |
| R10 | A consumer VPC whose ranges overlap the producer's must reach one internal service privately, without connecting the two networks. Which GCP feature? | `CLOUD_NAT`, `PSC`, `AUTHORIZED_NETWORKS` or `SHARED_VPC` |
| R11 | On EKS, an RDS database's security group must admit only the `payments` pods, not every pod on the same nodes. What do you use? | `NETWORK_POLICY`, `SG_FOR_PODS`, `NACL` or `NODE_SG` |
| R12 | In GKE, what do authorized networks restrict? | `CONTROL_PLANE` (who can reach the API server endpoint), `NODE_EGRESS`, `POD_INGRESS` or `LB_TRAFFIC` |

## Done when

`./verify.sh` prints PASS: `plan.json` is valid, `work/plan` (if present) produces valid plans
for every case, and every review answer is right. For the review it tells you how many are
wrong, not which.

## Rules

- Work the sizes on paper first, in `MY-NOTES.md`: for each region, the per-node block, the
  pod range prefix, the node prefix and the service prefix, with the arithmetic.
- Don't edit `requirements.json`, `cases/` or `verify.sh`.
- Don't guess-and-check the review against the grader. Each answer follows from the lesson
  or the linked documentation; write down why.
