# 17 Interview and review

Kubernetes interview drills, anti-pattern reviews, capstones. *(Vedmich & Dovnar)*

Lessons for this module are 📋 planned; see [CURRICULUM.md](../CURRICULUM.md). The drills below
are ready now.

## Drills

Ported drills are break/fix or build-to-spec exercises in `drills/<slug>/`, each with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh` and `MY-NOTES.md`. Same contract as every challenge: `verify.sh` exits `0` pass, `1` fail, `2` not runnable. Kubernetes drills use the k3d context `k3d-practice` and their own `drill-*` namespace; `teardown.sh` deletes it.

The `system-design` folder is a Staff-level design track graded by a rubric and mock rounds, not by `verify.sh`.

| Drill | Title | Budget | Needs |
|---|---|---|---|
| [e1](drills/e1-disk-full-phantom/) `e1-disk-full-phantom` | Linux: disk is full but nothing is using the space *(planned: spec only)* | ~30m | see Setup |
| [e2](drills/e2-postgres-connections/) `e2-postgres-connections` | Postgres: FATAL too many clients, and who is to blame *(planned: spec only)* | ~35m | see Setup |
| [e3](drills/e3-layered-latency/) `e3-layered-latency` | Diagnose 'the site is slow' across four layers *(planned: spec only)* | ~45m | see Setup |
| [system-design](drills/system-design/) | Staff-level system design: 13 prompts, rubric, mock rounds | 13 × ~1h | paper, a partner |
