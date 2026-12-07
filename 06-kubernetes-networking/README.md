# 06 Kubernetes networking

CNI, Services and kube-proxy, DNS (including ndots), Ingress and Gateway API, NetworkPolicy,
service mesh basics. *(Strong & Lancey)*

## Lessons

| # | Lesson | Challenge | Needs |
|---|---|---|---|
| l01 | [Linux networking under containers: namespaces, veth, bridges, routes, netfilter, conntrack, MTU](l01-linux-networking/) | break/fix: a hand-built node whose pods can't reach each other or the internet | Docker |
| l02 | [CNI and pod networking: the network model, CNI, IPAM, overlay vs routed vs VPC-native](l02-cni-pod-networking/) | build: a script that finds any pod's node, IP, pod CIDR, veth and routes | k3d `practice` (2 nodes), Docker, jq |
| l03 | [Services, kube-proxy and EndpointSlices](l03-services-kube-proxy/) | break/fix: ports, a readiness gate and a client IP lost behind a NodePort | k3d `practice` (2 nodes), Docker, jq |
| l04 | [Cluster DNS: CoreDNS, records, StatefulSet names, search path and ndots](l04-cluster-dns/) | break/fix: an app whose lookups fail and cost four questions each | k3d `practice`, jq |
| l05 | [Ingress and the Gateway API](l05-ingress-gateway-api/) | see the lesson | see the lesson |
| l06 | [NetworkPolicy](l06-network-policy/) | see the lesson | see the lesson |
| l07 | [Cloud networking for GKE and EKS](l07-cloud-networking/) | see the lesson | see the lesson |
| l08 | [Debugging cluster networking at scale](l08-debugging-network-at-scale/) | see the lesson | see the lesson |

Order: l01 to l04 build on each other; do them in order. Related drills: after l03 try
[k1](drills/k1-lb-redirect-loop-client-ip/) and [k2](drills/k2-lb-healthcheck-firewall/);
after l04, [i3](drills/i3-dns-ndots-latency/).

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [i1](drills/i1-tls-missing-intermediate/) `i1-tls-missing-intermediate` | TLS: fine in the browser, broken everywhere else | ~35m | Docker + Compose, openssl, curl |
| [i2](drills/i2-tls-wrong-vhost/) `i2-tls-wrong-vhost` | TLS: the wrong site answers for a name nobody configured *(planned: spec only)* | ~30m | see Setup |
| [i3](drills/i3-dns-ndots-latency/) `i3-dns-ndots-latency` | DNS: every external call does three lookups | ~35m | k3d `practice` cluster, kubectl |
| [i4](drills/i4-mtls-after-ca-rotation/) `i4-mtls-after-ca-rotation` | mTLS: every service-to-service call fails after the CA rotation | ~35m | Docker + Compose, openssl, curl |
| [k1](drills/k1-lb-redirect-loop-client-ip/) `k1-lb-redirect-loop-client-ip` | LB: the login page loops, and the audit log blames one address | ~35m | Docker + Compose, openssl |
| [k2](drills/k2-lb-healthcheck-firewall/) `k2-lb-healthcheck-firewall` | LB: every backend marked down after the firewall change | ~30m | Docker + Compose, curl |
