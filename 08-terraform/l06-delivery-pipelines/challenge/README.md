# l06 challenge: a promotion pipeline you can trust

**Type:** build-to-a-contract, with a security fix. **Time:** 60-120 minutes.
**Needs:** Terraform 1.9+, jq, bash, `flock` (util-linux), and network access to the Terraform
registry for `hashicorp/local` and `hashicorp/random`. No cloud account; state is local.

## The ticket

> **PLAT-3188** · The app pipeline is not fit for prod
>
> The deploy job for the app calls `pipeline.sh`. In the last two weeks:
>
> - Prod got a change nobody reviewed: the job re-plans at apply time, so what was applied
>   was not what was approved in the PR.
> - Stage failed half-way and the job carried on and applied prod anyway.
> - Two runs overlapped and fought over the same state.
> - The payments API token and the database password are both in the build log, which
>   the whole engineering org can read.
> - Someone edited stage by hand and nobody noticed for a week.
>
> Rewrite `pipeline.sh` so it does what the contract below says. The token comes from the CI
> secret store in the environment variable `API_TOKEN`.

## The layout

```
work/
  pipeline.sh          the first draft; you rewrite it
  modules/app/         the module every environment deploys
  envs/dev|stage|prod/ one root module per environment, local state in each
```

Each environment's apply writes `envs/<env>/out/app.conf` and `envs/<env>/out/secret.env`
(stand-ins for the cloud resources and a secret manager entry).

## The contract for `pipeline.sh <command>`

Environments are always processed in the order **dev, stage, prod**. Status lines start at
the beginning of a line, on stdout or stderr:

| Command | Does | Prints | Exit |
|---|---|---|---|
| `plan` | `init` and plan every environment to a saved plan file `envs/<env>/tfplan`. Changes no state. | `PLANNED <env>` per environment; `FAILED <env>` if one fails | `0` all planned, `1` otherwise |
| `apply` | Applies each environment's **saved** plan, in order. Stops at the first environment that fails. Never applies anything that wasn't in a saved plan. | `APPLIED <env>` per success; `STALE <env>` if the saved plan no longer matches the state; `FAILED <env>` for any other failure | `0` all applied, `1` otherwise |
| `drift` | Checks every environment for drift between real resources and state. Changes no state and no files. | `DRIFT <env>` for each environment with drift (`CLEAN <env>` for the others is fine) | `0` no drift, `2` drift, `1` error |

Also:

- **One run at a time.** Every command takes an exclusive lock on the file
  `.pipeline.lock` next to `pipeline.sh` (use `flock`). If another run holds it, print
  `LOCKED` and exit `1` straight away, without touching any environment.
- **No secrets in the log.** Nothing any command prints may contain the value of
  `API_TOKEN` or any environment's database password. The app still needs both:
  `secret.env` must keep `API_TOKEN=<token>` and `DB_PASSWORD=<password>`.

## Setup

```bash
./setup.sh
cd work
API_TOKEN=dummy-token ./pipeline.sh plan      # watch what the draft prints
```

## Done when

- Your own runs of `plan`, `apply` and `drift` behave as the table says, and the token and
  passwords appear nowhere in the output.
- `./verify.sh` prints PASS. In fresh copies of `work/` it runs: a clean `plan`, `apply`,
  `drift`; drift injected by editing stage's `app.conf` by hand; a stale plan (stage applied
  by someone else after `plan`); an environment whose apply fails; and a second run while
  the lock is held. It searches everything the pipeline printed for the secrets.

## Rules

- Bash, `terraform`, `jq` and coreutils/util-linux only.
- You may change `modules/app` and `envs/*` as long as each environment still produces the
  same `app.conf` and `secret.env` contents. Read what the module outputs before deciding.
- Don't edit `verify.sh` or anything in `starter/`.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh
```
