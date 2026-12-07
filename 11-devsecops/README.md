# 11 DevSecOps

Supply chain (SBOMs, signing, admission), secrets management, policy as code, scanning in
pipelines, compliance environments. *(Swaraj; Rosso et al.)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [j1](drills/j1-secret-in-docker-inspect/) `j1-secret-in-docker-inspect` | Secrets: the password every developer can read | ~35m | Docker + Compose |
| [j2](drills/j2-secret-in-git-history/) `j2-secret-in-git-history` | Git: the key was removed four months ago | ~40m | git, Python 3 |
