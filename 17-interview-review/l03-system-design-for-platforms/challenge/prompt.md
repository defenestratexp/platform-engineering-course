# Design prompt: a regional image mirror for the fleet

You are the staff engineer on the platform team. The company runs a GKE fleet in three
regions (the numbers are in `inputs.yaml`). Today every node pulls images straight from a
single registry in one region. Last quarter that cost three incidents:

- a registry rate limit during a fleet-wide node upgrade left thousands of Pods in
  `ImagePullBackOff` for 40 minutes;
- an inter-region network event made pulls in the other two regions time out;
- cross-region egress for image pulls is now the platform's third-largest line item.

Leadership wants a **regional image mirror**: a pull-through cache in each region that
nodes pull from first, falling back to the source registry. It must not become a new single
point of failure, must not let a poisoned or unsigned image into a cluster, and has to be
rolled out to a fleet that is already serving production without a big-bang cut-over.

Write the design doc you would bring to the architecture review, using
`work/design.md` (from `starter/design.md`).

## Definitions for the Capacity section

Compute these from `inputs.yaml`. Show the arithmetic in the doc's prose if you like; the
YAML block holds the results.

| Key | Meaning |
|---|---|
| `total_nodes` | nodes in the whole fleet |
| `peak_pulls_per_second` | image pulls per second across the fleet at peak |
| `peak_fleet_gbps` | bandwidth the mirrors serve across the fleet at peak, in Gbps |
| `peak_region_gbps` | the same for one region (load is even across regions) |
| `mirror_replicas_per_region` | replicas needed to serve one region's peak, rounded up, **plus one** so a replica can fail at peak (N+1) |
| `upstream_gb_per_hour_peak` | GB per hour fetched from the source registry at peak across the fleet: the bytes the mirrors miss |
| `storage_tb_per_region` | storage one regional mirror needs for the retained image versions, plus headroom, in TB |
| `error_budget_minutes` | minutes of total unavailability the availability SLO allows per window |
