# 06 Kubernetes networking

CNI, Services and kube-proxy, DNS (including ndots), Ingress and Gateway API, NetworkPolicy,
service mesh basics. *(Strong & Lancey)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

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
