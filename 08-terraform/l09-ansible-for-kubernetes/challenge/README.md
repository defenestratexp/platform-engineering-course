# l09 challenge: a deploy role you can run twice

**Type:** break/fix. **Time:** 45-90 minutes.
**Needs:** the k3d `practice` cluster, kubectl, Python 3.12+ with `venv`, and network access
once (PyPI and Ansible Galaxy) unless you already have ansible-core with the
`kubernetes.core` collection and the `kubernetes` Python client. `ansible-lint` is optional.

## The ticket

> **PLAT-3342** · web app deploy role is not safe to run
>
> We moved the web app's deploy from a wiki page of `kubectl` commands into an Ansible role,
> one inventory per environment. It "works on my machine", but:
>
> - Every run reports changes, even when nothing changed, so nobody trusts the output and
>   the `--check` preview shows nothing useful.
> - Prod is supposed to run 3 replicas and dev 1. Both run something else.
> - The prod run has never got past the config step.
> - The first run into a fresh namespace always fails at the smoke test; running it again
>   "fixes" it.
> - The API tokens are in the repo in plain text. Security wants them encrypted before the
>   repo is shared. Use ansible-vault with the password file in `work/.vault-pass`.
>
> Done means: a second run of either environment reports `changed=0`, and a `--check --diff`
> run after a deploy predicts no changes.

## The layout

```
work/
  site.yml                      one play: the webapp role against the "cluster" group
  ansible.cfg, requirements.yml, .ansible-lint
  .vault-pass                   your vault password (random; never commit a file like this)
  inventories/dev/              hosts.yml, group_vars/all/{main,secrets}.yml
  inventories/prod/             same, prod values
  roles/webapp/                 defaults/, vars/, tasks/, templates/
```

Each environment deploys to its own namespace, `m08-l09-dev` or `m08-l09-prod`: a
Deployment, ConfigMap, Secret and Service, all named `web` / `web-config` / `web-secrets`.

## Setup

```bash
./setup.sh                 # installs a pinned ansible-core + kubernetes.core into .cache/ if needed
eval "$(./tools.sh)"       # put that toolchain on PATH in this shell
cd work
ansible-playbook -i inventories/dev site.yml
ansible-playbook -i inventories/dev site.yml     # and again
ansible-playbook -i inventories/prod site.yml
```

`setup.sh` never installs anything system-wide: the virtualenv and the collection live in
`challenge/.cache/`. Optional: `./tools.sh --with-lint` adds `ansible-lint` there too.

## Done when

`./verify.sh` prints PASS. It:

1. Searches everything under `work/` for the two API tokens in plain text, and checks that
   something there is vault-encrypted.
2. Deletes both namespaces, then for dev and then prod runs
   `ansible-playbook -i inventories/<env> site.yml --vault-password-file work/.vault-pass`
   (with `-e kube_context=<the drill context>`): the first run must succeed from nothing,
   the second must report `changed=0`, and a `--check --diff` run after that must succeed
   and predict `changed=0`.
3. Checks the cluster after each run: namespace labels `team=web` and `env=<env>`, the
   replica count from that environment's inventory (all ready), the ConfigMap's `APP_ENV`,
   `APP_LOG_LEVEL` and `APP_BANNER` exactly as the inventory sets them, the right token in
   Secret `web-secrets` key `API_TOKEN`, and Service `web` on port 80.
4. Runs `ansible-lint` in `work/` if it is installed (profile from `work/.ansible-lint`). If
   it isn't installed, this step is skipped and doesn't affect the grade.

## Rules

- Keep `site.yml`, the `inventories/dev` and `inventories/prod` directories, and the
  environment values in `group_vars/all/main.yml`. Everything else in `work/` is yours to
  change: tasks, templates, role layout, how the secrets are stored.
- Don't change the token values, and keep using `work/.vault-pass` as the vault password.
- `kubectl` is fine for looking. The fix goes in the playbook, not in hand edits to the
  cluster: the grader starts from empty namespaces.
- Don't edit `verify.sh`, `tools.sh` or anything in `starter/`.
- Fill in `MY-NOTES.md`.

## Clean up

```bash
./teardown.sh          # deletes the m08-l09-* namespaces and work/
./teardown.sh --all    # also deletes the pinned toolchain in .cache/
```
