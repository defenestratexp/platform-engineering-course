# l01 challenge: the platform inventory

**Type:** build to a contract. **Time:** 60-90 minutes. **Needs:** Terraform 1.9+, `jq`, and
network access to the Terraform registry for `hashicorp/local`. No cloud account: the whole
challenge is expressions, outputs and one local file.

## The ticket

> **PLAT-1120** · One description of the platform, many views of it
>
> Every team keeps its own spreadsheet of which services run in which environment and
> region, and the subnet plan lives in a fourth place. We want **one** typed input that
> describes the platform, and Terraform to derive the rest from it: the instance list
> other modules will `for_each` over, the subnet per environment and region, and the
> inventory file the ops tooling reads.
>
> Bad input must be stopped at plan time with a message a human can act on, not with a
> stack of function errors from deep inside a `for` expression.

## Setup

```bash
./setup.sh
```

This copies `starter/` into `work/`: `versions.tf` (pins `hashicorp/local`) and an empty
`main.tf`. You write the rest in `work/`, in as many `.tf` files and templates as you like.
Try it against the fixtures:

```bash
terraform -chdir=work init
terraform -chdir=work apply -var-file=../fixtures/basic.tfvars
terraform -chdir=work output -json
terraform -chdir=work plan -var-file=../fixtures/bad-port.tfvars    # must fail
```

`fixtures/expected/` holds the outputs the two valid fixtures must produce.

## The contract

### Input

One variable, `platform`. Its shape (see `fixtures/basic.tfvars`):

| Attribute | Type | Required | Meaning |
|---|---|---|---|
| `name` | string | yes | platform name |
| `base_cidr` | string | yes | IPv4 block every subnet is cut from |
| `regions` | map of objects | yes | region name → `{ index = number }` |
| `environments` | map of objects | yes | environment name → see below |
| `environments.*.slot` | number | yes | the environment's position inside each region block |
| `environments.*.regions` | list of strings | yes | regions the environment runs in |
| `environments.*.services` | map of objects | no, default `{}` | service name → see below |
| `…services.*.port` | number | yes | listening port |
| `…services.*.replicas` | number | no, default `1` | replica count |
| `…services.*.public` | bool | no, default `false` | exposed to the internet |

### Validation

Each rule must reject bad input when `terraform plan` runs, through the variable's
type or a `validation` block (so the error is `Invalid value for variable` or
`Invalid value for input variable`). The error message must contain the word in the
right-hand column.

| Rule | Message must mention |
|---|---|
| `name` is 2-20 characters: lowercase letters, digits and `-`, starting with a letter | `name` |
| `base_cidr` is a valid IPv4 CIDR block with a prefix of `/16` or shorter (`/8`, `/12`, `/16` ...) | `base_cidr` |
| every region `index` is a whole number from 0 to 255, and no two regions share one | `index` |
| every environment `slot` is a whole number from 0 to 15, and no two environments share one | `slot` |
| every environment lists at least one region, each one defined in `regions`, none twice | `regions` |
| `replicas` is a whole number from 1 to 10 | `replicas` |
| `port` is a whole number from 1024 to 65535, and is required | `port` |

### Outputs

**`subnets`**: a map with one entry per environment and region the environment runs in,
keyed `"<env>/<region>"`. The value is the CIDR block numbered
`regions[region].index * 16 + slot` when `base_cidr` is extended by **12 bits**. (So with a
`/8` base each region owns a `/16`, and each environment a `/20` inside it.)

**`instances`**: a map with one entry per service, per region its environment runs in,
keyed `"<env>/<region>/<service>"`. The value is an object with exactly these attributes:
`env`, `region`, `service`, `replicas`, `port`, `public` (defaults applied) and `subnet`
(that environment and region's entry in `subnets`).

**`region_services`**: a map keyed by region. The value is the sorted list of distinct
service names running in that region in any environment. Only regions with at least one
service appear.

**`public_hosts`**: a sorted list of `"<service>.<region>.<env>.<name>.example.com"` for
every instance with `public = true`. An empty list when there are none.

**`inventory`**: a string, rendered from a template file with `templatefile`, and also
written by a `local_file` resource to `rendered/inventory.ini` inside the configuration
directory (`"${path.module}/rendered/inventory.ini"`). The format, exactly:

```
# <name> inventory

[<env>/<region>] <subnet>
<service> replicas=<n> port=<p>
<service> replicas=<n> port=<p> public

[<env>/<region>] <subnet>
...
```

A header line; then for every key of `subnets` in sorted order, a blank line, the section
line, and one line per service in that environment, sorted by service name (` public`
appended only for public services). An environment and region with no services is just its
section line. The file ends with exactly one newline. `fixtures/expected/*.json` shows
the exact strings.

## Done when

- Both valid fixtures, and a hidden one, apply and produce exactly the contracted outputs
  and file, and a second plan shows no changes.
- Both invalid fixtures, and a dozen hidden ones (one broken rule each), fail at plan
  time with a message that mentions the word from the table.
- `./verify.sh` prints PASS. It works on a copy of `work/`, so your own state is untouched.

## Rules

- No AI assistance. Use `terraform console` to try every expression before you rely on it.
- Allowed providers: `hashicorp/local`, `hashicorp/random`, `hashicorp/null`, pinned in
  `required_providers`. No `external` data source, no scripts.
- Don't edit `fixtures/` or `verify.sh`.
- In `MY-NOTES.md`, answer the questions there.

## Clean up

```bash
./teardown.sh
```
