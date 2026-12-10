# l09 Ansible for Kubernetes: configuration management next to Terraform and GitOps

By the end you can say where Ansible belongs next to Terraform and Argo CD (and where it
doesn't), write a role that deploys to Kubernetes with the `kubernetes.core` collection and
runs a second time without changing anything, predict which value wins when the same
variable is set in three places, keep secrets in the repository encrypted with
`ansible-vault`, and run the whole thing from CI with lint and a check-mode preview.

## Why it matters on a platform team

Most platform teams that run Terraform and Argo CD still have Ansible somewhere: it builds
the self-managed clusters (Kubespray is an Ansible project), bootstraps the GitOps
controller itself, patches nodes, and runs the day-2 runbooks (drain this node pool, rotate
that certificate). Ansible code written like a shell script is the source of a particular
kind of incident: a "deploy" that reports `changed` every time, so nobody can tell a no-op
from a real change, or a secret that sits in plain text in a public repo. Knowing the tool's
model, and its limits, is what lets you keep that code honest.

## Concepts

### Provisioning, configuration, reconciliation

Three jobs that infrastructure tools do, and which tool usually owns each:

| Job | Question it answers | Typical tool | Remembers what it did? |
|---|---|---|---|
| **Provisioning** | which resources exist (VPCs, clusters, node pools, buckets)? | Terraform | Yes: the **state** file, and a **plan** that diffs code against it |
| **Configuration** | what is inside them (packages, files, kernel settings, cluster add-ons)? | Ansible | No: every run reads the live system and acts on the difference |
| **Continuous reconciliation** | does the cluster *still* match git, right now? | Argo CD / Flux ([module 10](../../10-cicd-gitops/)) | Git is the record; a controller re-checks every few minutes |

The middle column is the important difference from Terraform. Ansible has **no state file**.
A task such as "this ConfigMap should exist with these keys" is checked against the API every
run, which is why there's nothing to lock or corrupt, and also why **deleting a task deletes
nothing**. In Terraform, removing a resource block makes the next plan destroy the resource;
in Ansible, the object stays in the cluster until a task says `state: absent`. Cleanup is
code you write.

Ansible is also **push-once**: it changes things when someone (or a pipeline) runs it, and
then stops. Between runs nothing notices drift. A GitOps controller runs all the time and
puts things back.

### When not to use Ansible for Kubernetes

- **Application manifests that a GitOps controller already deploys.** If Argo CD owns a
  Deployment and an Ansible play also applies it, the two fight: each run changes fields the
  other one set, and with server-side apply you get field-manager conflicts. One owner per
  object.
- **Anything that needs continuous drift correction.** Ansible only finds drift when it runs.
- **Templating a Helm chart's job.** If a chart exists, install it (the `helm` module below)
  rather than re-writing its manifests in Jinja2.

Where Ansible earns its place: building and patching self-managed clusters (kubeadm,
Kubespray, node OS configuration), **bootstrapping** a cluster in order (CRDs, then the
controllers that use them, then Argo CD itself, then the root Application), orchestration
that crosses system boundaries (create a database user, then the Kubernetes Secret, then
roll the Deployment), and runbooks (`k8s_drain` a node pool one node at a time). In a shop
without GitOps it can also be the deployer, as in this lesson's challenge.

### How a run works

The **control node** is the machine running `ansible-playbook`. An **inventory** lists the
**hosts** it acts on, grouped. A **playbook** is a list of **plays**; a play maps hosts to
**tasks**; each task calls one **module** with arguments. For an ordinary server, Ansible
copies a small Python program for each task to the host over SSH, runs it there with the
host's Python, and reads back a JSON result (`ok`, `changed`, `failed`, or `skipped`).

Kubernetes is different: there is nothing to SSH into. The `kubernetes.core` modules run
**on the control node** and talk to the API server with the Python `kubernetes` client and a
kubeconfig, exactly like `kubectl`. So a Kubernetes inventory usually has one "host" that is
really the controller:

```yaml
# inventories/dev/hosts.yml
cluster:
  hosts:
    practice:
      ansible_connection: local                              # no SSH; run modules here
      ansible_python_interpreter: "{{ ansible_playbook_python }}"
```

The second line matters: modules run with the Python that `ansible_python_interpreter`
names, and that Python must have the `kubernetes` library. `ansible_playbook_python` is the
interpreter running `ansible-playbook` itself, so a virtualenv works without extra setup.

### Idempotency, check mode and diff

A task is **idempotent** when running it again against a system that is already correct
changes nothing and reports `ok`. Most modules get this by reading the current state first
and acting only on the difference. `kubernetes.core.k8s` does a GET, computes the change,
and only then patches.

`ansible.builtin.command` and `shell` can't do that: Ansible has no idea what
`kubectl create namespace web` means, so it reports `changed` every run (and the second run
of a `create` fails with `AlreadyExists`). You can bolt on `creates:`, `changed_when:` and
`failed_when:`, but for Kubernetes there is almost always a module that does it properly.
The test of an idempotent playbook is mechanical: run it twice, and the second
`PLAY RECAP` must say `changed=0`.

**Check mode** (`--check`) asks every module to predict what it would do without doing it.
The k8s modules use a **server-side dry run** (the API server runs validation, defaulting and
admission webhooks, then throws the result away), so the prediction is good. `command` and
`shell` tasks are skipped in check mode, which means a check run of a shell-heavy playbook
looks clean when it isn't. `--diff` prints the before and after of each change. Together,
`--check --diff` is Ansible's nearest thing to `terraform plan`: the preview to put on a pull
request, and the drift check to run on a schedule.

Two task keywords control this per task: `check_mode: false` runs a task for real even in a
check run (useful for read-only lookups whose results later tasks need), and
`changed_when: false` declares that a task never changes anything (a smoke test, a `get`).

### Inventories and variable precedence

One playbook, one inventory directory per environment, and only the data differs:

```
inventories/
  dev/
    hosts.yml
    group_vars/all/main.yml      webapp_replicas: 1
  prod/
    hosts.yml
    group_vars/all/main.yml      webapp_replicas: 3
```

`group_vars/<group>/` and `host_vars/<host>/` are loaded automatically for the inventory you
pass with `-i`. The trap is that a variable can be set in many places, and Ansible picks by
a fixed **precedence** order, not by which file you edited last. The ones you meet most, from
lowest to highest:

1. role `defaults/main.yml`
2. inventory `group_vars/all`, then `group_vars/<group>`, then `host_vars/<host>`
3. play `vars:` and `vars_files:`
4. role `vars/main.yml`
5. task and block `vars:`, `set_fact`, `register`
6. extra vars on the command line (`-e`), which beat everything

(The full list has 22 levels; it's in the docs linked below.) The rule of thumb that
follows: **a role's tunables go in `defaults/`**, where any inventory can override them.
`vars/` is for values the role's own logic depends on and that nobody should change, because
a value there silently beats your inventory. A related trap: `group_vars/` next to the
*playbook* outranks `group_vars/` in the *inventory*, so two directories with the same name
can disagree.

To see what the inventory says (not the roles):

```bash
ansible-inventory -i inventories/prod --graph --vars
ansible-inventory -i inventories/prod --host practice
```

### Roles and collections

A **role** is Ansible's unit of reuse: a directory with a fixed layout that a play pulls in
with `roles:`.

```
roles/webapp/
  defaults/main.yml     tunables (lowest precedence)
  vars/main.yml         fixed internals (high precedence)
  tasks/main.yml        the task list
  templates/            Jinja2 files, found by name from tasks in this role
  handlers/main.yml     tasks run only when notified by a task that changed something
  meta/main.yml         metadata and role dependencies
```

A **collection** is the package format for modules, plugins and roles under a namespace
(`kubernetes.core`, `amazon.aws`, `google.cloud`). `ansible-core` ships only
`ansible.builtin`; everything else is installed with `ansible-galaxy`, and a team pins the
versions in `requirements.yml` so every laptop and CI run uses the same code:

```yaml
collections:
  - name: kubernetes.core
    version: "6.6.0"
```

```bash
ansible-galaxy collection install -r requirements.yml
ansible-galaxy collection list kubernetes.core
```

Call modules by their **fully qualified collection name** (`kubernetes.core.k8s`, not `k8s`)
so a second collection with a module of the same name can't take over.

### The `kubernetes.core.k8s` module

`k8s` creates, updates and deletes any Kubernetes object, including custom resources. Its
main options:

- **The object.** `definition:` (inline YAML or a dict), `src:` (a manifest file on the
  controller), or `template:` (a Jinja2 file rendered on the controller, then parsed as YAML).
  A file may hold several documents separated by `---`.
- **`state`.** `present` (the default) creates the object or patches it to match;
  `absent` deletes it; `patched` patches an object that must already exist and never creates
  it.
- **How it updates.** By default `present` sends a merge patch of the fields you gave.
  `apply: true` uses client-side apply semantics (the `last-applied-configuration`
  annotation, like `kubectl apply`), so a field you *remove* from your manifest is also
  removed from the object. `server_side_apply:` with a `field_manager` name uses
  **server-side apply**: the API server records which manager owns each field and reports a
  conflict if another manager owns a field you set (`force_conflicts: true` takes it over).
  Server-side apply is the right choice when several tools touch one object, because the
  conflict surfaces instead of the tools silently overwriting each other.
- **Waiting.** By default the module returns as soon as the API server has accepted the
  object. `wait: true` makes it poll until the object is ready: for a Deployment, until the
  new ReplicaSet's pods are updated and available; for a Pod, until it's Ready.
  `wait_condition:` waits for a specific status condition instead (for example a CRD's
  `Established`, or a Job's `Complete`), and `wait_timeout` (seconds, default 120) bounds it.
  Without a wait, the next task runs against an object that exists but isn't working yet.
- **Where.** `kubeconfig:`, `context:`, `namespace:`. Rather than repeat `context:` on every
  task, set it once for the whole module group:

```yaml
- name: Deploy
  hosts: cluster
  gather_facts: false               # facts are about the controller; not needed here
  module_defaults:
    group/kubernetes.core.k8s:      # k8s, k8s_info, k8s_exec, k8s_scale, k8s_drain, ...
      context: "{{ kube_context }}"
```

The rest of the family: `k8s_info` (get and list, with `label_selectors`,
`field_selectors`, and its own `wait`), `k8s_exec`, `k8s_log`, `k8s_scale`, `k8s_drain`
(cordon, drain, uncordon), `k8s_rollback`, and `k8s_json_patch`.

### The `helm` modules

When software comes as a Helm chart, install the chart. The Helm modules run the `helm`
binary, so it must be installed on the controller:

```yaml
- name: Add the chart repository
  kubernetes.core.helm_repository:
    name: example-charts
    repo_url: https://charts.example.com

- name: Install or upgrade the release
  kubernetes.core.helm:
    name: ingress
    chart_ref: example-charts/ingress-controller
    chart_version: "4.12.1"           # pin it, like any other dependency
    release_namespace: ingress
    create_namespace: true
    values: "{{ ingress_values }}"    # a dict from group_vars, per environment
    wait: true
```

The module is idempotent: an unchanged release reports `ok`. For an accurate `--check`
prediction it uses the `helm diff` plugin when it's installed. `helm_template` renders a
chart without installing it, which is useful in tests.

### Templating manifests with Jinja2

`template:` renders the file with Jinja2 first and parses the result as YAML second. Jinja2
knows nothing about YAML, so it happily produces text that is no longer valid YAML, or worse,
valid YAML that means something else:

```yaml
data:
  BANNER: {{ banner }}        # banner = "maintenance: tonight"
```

renders as `BANNER: maintenance: tonight`, which fails with
`mapping values are not allowed here`. Values such as `yes`, `on`, `0755` or `1e3` parse as
booleans or numbers rather than strings. A ConfigMap's data must be strings, so the API
server rejects them. The fix is to let a filter produce correctly quoted YAML: `{{ banner |
to_json }}` (JSON strings are valid YAML strings), or `| to_yaml`/`| to_nice_yaml` for
whole structures. Quoting by hand (`"{{ banner }}"`) breaks as soon as a value contains a
double quote. Test templates with the values from **every** environment; the one with the
odd value is usually prod.

`{% if %}` blocks have the other classic problem: the lines they add must land at the right
indentation, and Jinja2's whitespace control (`{%-`, `-%}`) can pull lines together in ways
that are hard to see. Render to a file and read it (`ansible.builtin.template` with
`dest:` on localhost, or the `debug` of `lookup('template', ...)`) when in doubt.

### Secrets with ansible-vault

`ansible-vault` encrypts data with AES-256 using a password, so secrets can live in the
repository next to the code that uses them. Two styles:

- **Encrypt the whole file.** `ansible-vault encrypt group_vars/all/secrets.yml`. The file
  starts with the header `$ANSIBLE_VAULT;1.1;AES256` and is ciphertext from then on.
  `ansible-vault view` and `ansible-vault edit` decrypt it on the fly. Keep secret
  variables in their own file so the non-secret ones stay readable and reviewable.
- **Encrypt one value.** `ansible-vault encrypt_string --name db_password 'value'` prints a
  `db_password: !vault |` block to paste into an otherwise plain file.

Ansible decrypts vaulted data in memory when it loads it, given the password through
`--vault-password-file FILE` (or `--ask-vault-pass`, or `--vault-id label@source` when
different environments use different passwords). The password file is the new secret: it is
never committed (git-ignore it), and in CI it comes from the secret store.

Vault protects data **at rest** only. Once decrypted, the value is an ordinary variable,
and a failing task, a `debug`, `-v` output, or a `--diff` of a Secret can print it. Set
`no_log: true` on tasks that handle secrets. On the Kubernetes side, remember that a Secret's
`data` is only base64; whoever can read Secrets in the namespace can read the value.

### Testing: ansible-lint and Molecule

- **`ansible-lint`** is static analysis for playbooks and roles. It catches exactly the
  habits that break idempotency (`no-changed-when` for `command`/`shell` tasks,
  `command-instead-of-module`, `risky-shell-pipe`), missing fully qualified names, and
  YAML style. Its **profiles** (`min`, `basic`, `moderate`, `safety`, `shared`,
  `production`) are cumulative rule sets; a repo picks one in `.ansible-lint`. It also runs
  `ansible-playbook --syntax-check`.
- **Molecule** tests a role by running it. A **scenario** describes a disposable target and a
  sequence: `create` the target, `converge` (run the role), `idempotence` (run it again and
  fail if anything reports `changed`), `verify` (assertions, often a small playbook of
  `k8s_info` + `assert`), and `destroy`. For Kubernetes roles the target is usually a kind
  or k3d cluster made by the pipeline, with Molecule's `default` (delegated) driver doing
  nothing in `create`/`destroy`. The challenge's grader is a hand-rolled version of the same
  sequence.

### Running from CI

The pipeline shape from [l06](../l06-delivery-pipelines/) applies unchanged (one run per
environment at a time, OIDC instead of long-lived cloud keys, promotion in order). What is
specific to Ansible:

- **A pinned toolchain.** `ansible-core`, the Python libraries (`requirements.txt`) and
  collections (`requirements.yml`) at exact versions, ideally baked into an image. An
  **execution environment** is that image, built with `ansible-builder` and run with
  `ansible-navigator`.
- **On the pull request:** `ansible-lint`, then `ansible-playbook --check --diff` per
  environment as the preview. Check mode can't see through `command`/`shell`, which is one
  more reason to avoid them.
- **On merge:** the real run, then the same playbook again with `--check`, failing the job if
  anything would change. That is the idempotency test, run on every deploy.
- **Secrets:** the vault password from the CI secret store, written to a file with mode
  `0600` for the job or passed through a small script (`--vault-password-file` accepts an
  executable that prints the password). Cluster credentials come from the cloud's short-lived
  identity, not a kubeconfig in a CI variable.
- **Output:** `no_log` on secret-handling tasks, because CI logs are read by many more
  people than the vault password is.

## Try it

You need the k3d `practice` cluster. Use the pinned toolchain from this lesson's challenge
(it installs into `challenge/.cache/` only, never system-wide):

```bash
cd challenge
./setup.sh                  # once; installs ansible-core + kubernetes.core into .cache/ if needed
eval "$(./tools.sh)"        # puts that toolchain on PATH in this shell
ansible --version
ansible-galaxy collection list kubernetes.core
```

**1. An ad-hoc query.** Modules run on the controller, so `localhost` is enough:

```bash
ansible localhost -m kubernetes.core.k8s_info -a 'kind=Namespace name=kube-system context=k3d-practice'
```

Expect a green `localhost | SUCCESS` with the namespace object under `resources`.

**2. Idempotency.** In an empty scratch directory, `try.yml`:

```yaml
- name: Try kubernetes.core
  hosts: localhost
  gather_facts: false
  module_defaults:
    group/kubernetes.core.k8s:
      context: k3d-practice
  vars:
    greeting: hello
  tasks:
    - name: Namespace
      kubernetes.core.k8s:
        definition:
          apiVersion: v1
          kind: Namespace
          metadata:
            name: m08-l09-try
    - name: Config map
      kubernetes.core.k8s:
        definition:
          apiVersion: v1
          kind: ConfigMap
          metadata:
            name: greeting
            namespace: m08-l09-try
          data:
            GREETING: "{{ greeting }}"
    - name: The same thing through kubectl
      ansible.builtin.command: kubectl --context k3d-practice -n m08-l09-try get configmap greeting
```

```bash
ansible-playbook try.yml        # changed=3
ansible-playbook try.yml        # changed=1: only the command task
```

(The `No inventory was parsed` warnings are expected: the play only uses the implicit
`localhost`.) The k8s tasks report `ok` the second time. The `command` task says `changed` every time,
even though `get` changes nothing.

**3. Check and diff.**

```bash
ansible-playbook try.yml --check --diff -e greeting=bonjour
```

The Config map task prints a `--- before` / `+++ after` diff of the object as JSON, with
`-        "GREETING": "hello"` and `+        "GREETING": "bonjour"`, and reports `changed`.
The command task says `skipping`. Nothing was written:
`kubectl --context k3d-practice -n m08-l09-try get configmap greeting -o jsonpath='{.data}'`
still prints `{"GREETING":"hello"}`.

**4. Precedence.** `-e` beats the play's `vars:`; run step 2 again with
`-e greeting=bonjour` and the config map changes. Now add `greeting: hi` as task-level
`vars:` on the Config map task and run with `-e greeting=bonjour` once more: the result is
still `bonjour`, because extra vars outrank everything.

**5. Vault.**

```bash
echo 'not-a-real-password' > pass.txt
ansible-vault encrypt_string --vault-password-file pass.txt --name api_token 's3cret'
```

Prints `api_token: !vault |` followed by `$ANSIBLE_VAULT;1.1;AES256` and lines of hex. Paste
that into a vars file and the plain text exists nowhere in the repo.

Clean up:

```bash
kubectl --context k3d-practice delete namespace m08-l09-try
```

## Common mistakes

- **`command: kubectl ...` for things a module does.** Reports `changed` every run, is
  skipped by `--check`, and the second `create` fails with
  `Error from server (AlreadyExists)`. Use `kubernetes.core.k8s`.
- **No wait before a dependent task.** The next task lists pods and gets an empty list:
  `object has no element 0`, or execs into a container that isn't running yet. It passes on
  the second run (the pods exist by then), which makes it look flaky. Add `wait: true`.
- **Tunables in role `vars/`.** The inventory says 3 replicas, the cluster runs 2, and
  `ansible-inventory --host` shows 3 because it doesn't know about roles. Move them to
  `defaults/`.
- **Unquoted Jinja2 in YAML.** `mapping values are not allowed here` for the environment
  whose value contains `:`, or a ConfigMap rejected because a value parsed as a boolean.
  Use `| to_json`.
- **Vaulted but logged.** The secret is encrypted in git and printed by `-v`, a failed
  `shell` task's command line, or `--diff`. `no_log: true`.
- **Vault password file committed** next to the vault. Then the vault is decoration.
- **"Idempotent" without running it twice.** The only proof is a second run with
  `changed=0`.
- **Missing Python library.** `Failed to import the required Python library (kubernetes)`
  means `ansible_python_interpreter` points at a Python without it; set it to
  `{{ ansible_playbook_python }}` for the local connection.
- **Removing a task to remove an object.** Nothing is deleted; there is no state. Write the
  `state: absent` task, run it everywhere, then remove it.

## AWS ↔ GCP

| Concern | AWS | GCP |
|---|---|---|
| Collection | `amazon.aws`, `community.aws` | `google.cloud` |
| Kubeconfig for the k8s modules | `aws eks update-kubeconfig --name CLUSTER` | `gcloud container clusters get-credentials CLUSTER --region REGION` (needs `gke-gcloud-auth-plugin`) |
| Dynamic inventory of VMs | `amazon.aws.aws_ec2` inventory plugin | `google.cloud.gcp_compute` inventory plugin |
| Secrets beyond vault | `amazon.aws.secretsmanager_secret` lookup, SSM Parameter Store lookup | Secret Manager lookup in `google.cloud` (`gcp_secret_manager`) |
| CI identity | OIDC role assumed by the job; the EKS access entry maps the role into the cluster | Workload Identity Federation; IAM role on the GKE cluster |

## Check yourself

1. Terraform removes a resource when you delete its block. What happens when you delete a
   `kubernetes.core.k8s` task from a playbook, and why?
2. A playbook's second run reports `changed=2` and nothing is actually different. Name two
   likely causes.
3. The prod inventory sets `replicas: 3`, the role sets `replicas: 2`, and prod runs 2. Where
   in the role is the 2, and what's the fix?
4. Why does `--check` say everything is fine for a playbook made mostly of `shell` tasks?
5. A ConfigMap template works in dev and fails in prod with `mapping values are not allowed
   here`. What's different about prod, and how do you make the template safe for any value?
6. The API token is vault-encrypted in git. List two ways it can still end up in a CI log.

<details>
<summary>Answers</summary>

1. Nothing happens to the object. Ansible keeps no state; it only acts on what tasks
   describe, so an object no task mentions is simply not looked at. To remove it, write a
   task with `state: absent`, run it everywhere, then delete the task.
2. `command`/`shell` tasks without `changed_when` (always `changed`); a template that renders
   something different each run (a timestamp, a random value, an unsorted dict); a field the
   API server normalises (for example `cpu: 0.5` read back as `500m`), so the module sees a
   difference every time.
3. In `roles/<role>/vars/main.yml`, which outranks inventory `group_vars`. Move it to
   `defaults/main.yml`, which inventory overrides.
4. `command` and `shell` are skipped in check mode (Ansible can't predict what an arbitrary
   command would do), so nothing is reported as changed.
5. One of prod's values contains `:` (or another YAML special), so the rendered line is
   invalid YAML. Render values through `| to_json` (or `to_yaml`) instead of pasting them
   raw.
6. Any two of: `-v` output of a task that uses it; a failing `shell`/`command` task printing
   its command line; `--diff` on a task that templates it into a file or a Secret's
   `stringData`; a `debug` task; `register` output dumped later. `no_log: true` stops these.

</details>

## The challenge

[challenge/README.md](challenge/README.md): a role that deploys a small web app to dev and
prod namespaces on k3d. It reports changes on every run, deploys the wrong number of
replicas, can't deploy prod at all, races its own smoke test, and keeps the API tokens in
plain text. Make it pass twice in a row, per environment, with the secrets vaulted.

## Further reading

- *Ansible for Kubernetes by Example* (Berton), ch 2 "Ansible Language Code" (inventory,
  variables, vault, roles, collections), ch 4 "Ansible for K8s Tasks" (`kubernetes.core`,
  the `k8s` module family), ch 6 "Ansible for K8s Management" (the Helm modules), ch 8
  "Ansible for Enterprise" (controller, execution environments, signing).
- *The DevOps Solutions Handbook* (Cade), ch 4 "Infrastructure as Code" (provisioning versus
  configuration), ch 5 "Configuration Management" (idempotency, roles, per-environment
  inventories, check mode, vault).
- `kubernetes.core` collection: <https://docs.ansible.com/ansible/latest/collections/kubernetes/core/>
- `k8s` module: <https://docs.ansible.com/ansible/latest/collections/kubernetes/core/k8s_module.html>
- `helm` module: <https://docs.ansible.com/ansible/latest/collections/kubernetes/core/helm_module.html>
- Variable precedence: <https://docs.ansible.com/ansible/latest/playbook_guide/playbooks_variables.html#understanding-variable-precedence>
- Check mode and diff mode: <https://docs.ansible.com/ansible/latest/playbook_guide/playbooks_checkmode.html>
- Ansible Vault: <https://docs.ansible.com/ansible/latest/vault_guide/index.html>
- Module defaults and groups: <https://docs.ansible.com/ansible/latest/playbook_guide/playbooks_module_defaults.html>
- ansible-lint: <https://docs.ansible.com/projects/lint/>
- Molecule: <https://docs.ansible.com/projects/molecule/>
