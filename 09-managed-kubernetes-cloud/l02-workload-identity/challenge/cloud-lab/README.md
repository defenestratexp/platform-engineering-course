# l02 ☁ cloud labs (optional)

The offline challenge in [`../`](../README.md) is the graded one. These labs are the same
diagnosis on a real cluster, for when you have a sandbox account and an hour.

| Lab | Builds | Cost (estimate, as of 2026-12) | Status |
|---|---|---|---|
| [gke/](gke/) | zonal GKE Standard, 1 Spot e2-small, bucket, GSA impersonation with one broken link | about $0.11/h (about $0.01/h with the GKE free tier credit) | ☁ untested: validate only |
| [eks/](eks/) | EKS, 1 Spot t3.small, bucket, IRSA with one broken link | about $0.12/h | ☁ untested: validate only |

Every resource is labelled or tagged `course=platform-engineering`, and project and account
IDs come from your credentials and variables, never from the code. `teardown.sh` runs
`terraform destroy` and then checks that nothing with that label or tag is left.
