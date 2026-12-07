# 03 Go for DevOps tooling

CLIs (flags, cobra, config, output formats), files and processes, HTTP clients, calling cloud
and Kubernetes APIs, packaging and releasing tools. *(Gerardi; Doak & Justice; Polat)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

Timed scripting exercises in the style of a live coding screen. `gen.py` builds hidden test inputs, `verify.sh` compares the sha256 of your program's output (never the output itself). Write `solve.py`, or `solve.sh` (which wins when it exists and can just `exec` a Go binary you built). A stub `solve.*` makes `verify.sh` exit 2 until you replace it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [s1](drills/s1-log-5xx-top-clients/) `s1-log-5xx-top-clients` | Scripting: which clients are eating the 5xx budget | ~20m | Python 3 |
| [s2](drills/s2-pod-health-report/) `s2-pod-health-report` | Scripting: which pods are sick, cluster-wide | ~20m | Python 3 |
| [s3](drills/s3-cert-expiry-inventory/) `s3-cert-expiry-inventory` | Scripting: what expires before the change freeze | ~25m | Python 3 |
| [s4](drills/s4-inventory-drift/) `s4-inventory-drift` | Scripting: what's running that nobody asked for | ~30m | Python 3 |
| [s5](drills/s5-retry-decorators/) `s5-retry-decorators` | Scripting: decorators for the deploy tooling | ~35m | Python 3 |
| [s6](drills/s6-error-burst-alerts/) `s6-error-burst-alerts` | Scripting: page on error bursts, not on every error | ~30m | Python 3 |
| [s7](drills/s7-latency-percentiles/) `s7-latency-percentiles` | Scripting: which endpoint is actually slow | ~20m | Python 3 |
| [s8](drills/s8-rate-limiter/) `s8-rate-limiter` | Scripting: one noisy client takes the gateway down | ~20m | Python 3 |
| [s9](drills/s9-config-diff/) `s9-config-diff` | Scripting: what actually changed in the config | ~25m | Python 3 |
| [s10](drills/s10-deploy-waves/) `s10-deploy-waves` | Scripting: in what order do we bring the platform back | ~25m | Python 3 |
| [s11](drills/s11-fs-usage-check/) `s11-fs-usage-check` | Bash: the disk check that pages at 3 a.m. for nothing | ~20m | Python 3 |
| [s12](drills/s12-old-big-files/) `s12-old-big-files` | Bash: the disk is full and nobody knows what's on it | ~20m | Python 3 |
| [s13](drills/s13-backup-retention/) `s13-backup-retention` | Bash: the backup volume fills up every Sunday | ~25m | Python 3 |
