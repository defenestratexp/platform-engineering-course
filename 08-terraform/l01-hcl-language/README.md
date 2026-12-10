# l01 The HCL language: types, expressions, iteration

By the end you can read any Terraform expression and say what type it produces, reshape
nested input into the maps that `for_each` wants, generate repeated blocks with `dynamic`,
and write typed, validated variables that reject bad input before anything is planned.

## Why it matters on a platform team

A large estate is described by data: environments, regions, services, CIDR plans. The
modules that build it are mostly data transformation, turning one nested description into
the flat, stably keyed maps that resources iterate over. When that transformation is wrong,
you get resources keyed by list position (churn on every change), or errors from deep inside
a `for` expression that nobody can read. When it is right, adding a region is a one-line
change to a `tfvars` file and a plan with only `+` in it.

This lesson builds on [f08 Terraform mental model](../../00-fundamentals/f08-terraform-mental-model/),
which covered addresses, state, `count` versus `for_each` and `moved`. Here the focus is the
language itself.

## Concepts

### Blocks, arguments and expressions

Everything in a `.tf` file is either a **block** or an **argument**.

```hcl
resource "google_compute_subnetwork" "app" {   # block: type, two labels, a body
  name          = "app-europe-west1"           # argument: name = expression
  ip_cidr_range = "10.0.0.0/20"

  secondary_ip_range {                         # nested block: no "=", may repeat
    range_name    = "pods"
    ip_cidr_range = "10.64.0.0/14"
  }
}
```

- A **block** has a type keyword, zero to two labels and a body in braces. The top-level
  types you meet daily: `terraform`, `provider`, `variable`, `locals`, `resource`, `data`,
  `module`, `output`, plus the refactoring blocks `moved`, `import`, `removed`, and `check`.
- An **argument** is `name = expression`, and it can appear only once in a body.
- A **nested block** (like `secondary_ip_range`) has no `=` and can usually repeat. The
  provider's schema decides which names are arguments and which are blocks. A map-valued
  argument (`labels = { ... }`) looks similar; the `=` is how you tell them apart.

Everything on the right of `=` is an **expression**: a literal, a reference
(`var.region`, `local.labels`, `google_compute_network.main.id`), an operator, a function
call, a conditional, a `for` expression or a template string. Terraform evaluates
expressions in dependency order, not file order, and every value is set once per run.
There is no reassignment; you derive a new `local` instead.

### Types

Every value has a type. Knowing which one you have explains most confusing errors.

**Primitive types:** `string`, `number` (one type for integers and fractions, so `2.5` is a
valid `number`) and `bool`.

**Collection types** hold any number of elements of **one** type:

| Type | Ordered | Keys | Duplicates | Typical use |
|---|---|---|---|---|
| `list(T)` | yes | index `0..n-1` | allowed | ordered inputs, CIDR lists |
| `set(T)` | no (shown sorted) | none, you can't index it | dropped | `for_each` over names |
| `map(T)` | by key, sorted | arbitrary strings | n/a | labels, tags, lookups |

**Structural types** hold values of **different** types in a fixed shape:

| Type | Shape | Literal |
|---|---|---|
| `tuple([T1, T2])` | fixed length, a type per position | `["a", 1]` |
| `object({a = T1, b = T2})` | fixed attribute names, a type per attribute | `{ a = "x", b = 1 }` |

The literals `[...]` and `{...}` produce **tuples and objects**, not lists and maps. That is
why `type(["a", 1])` is `tuple([string, number])`, and why the `for_each` error below says
"you have provided a value of type tuple".

**Conversion rules.** Terraform converts automatically wherever a type is expected (a
variable's `type`, a resource argument, a function parameter):

- `number` and `bool` convert to `string` and back (`"8080"` → `8080`, `"true"` → `true`).
  A string that isn't a number fails: `a number is required`.
- A tuple converts to a list or set if all its elements can convert to one type:
  `tolist(["a", 1])` is `["a", "1"]` (the number became a string).
- An object converts to a map if all its values convert to one type.
- A map converts to an object if it has every attribute the object type needs. **Extra
  attributes are silently dropped**, so a typo in an optional attribute name is ignored,
  not rejected.
- A list converts to a set (duplicates dropped, order lost). A set converts to a list
  (sorted order for strings).
- `==` never converts: `1 == "1"` is `false`.

`any` in a type constraint means "work out a type from the value". `list(any)` still needs
all elements to share **one** type; it does not mean "a list of anything".

### Conditionals, splat and operators

```hcl
machine_type = var.env == "prod" ? "n2-standard-8" : "e2-standard-2"
```

Both results of a conditional must be convertible to one type (`cond ? "a" : 1` produces
the string `"1"` when false; `cond ? [] : {}` is an error). Recent Terraform versions
(1.12 and later) short-circuit `&&` and `||`; earlier ones evaluate both sides, so guard a
risky right-hand side with `try()` if you support older versions.

The **splat** `[*]` pulls one attribute out of every element of a list, set or tuple:
`google_compute_subnetwork.app[*].self_link`. It doesn't work on maps or on resources
that use `for_each` (those are maps of instances): use `values(x)[*].attr` or a `for`
expression. On a single value that might be null, `[*]` turns it into a zero- or
one-element list, which is handy with `dynamic` blocks.

### for expressions

A `for` expression builds a new collection from an old one. Square brackets produce a
tuple, braces produce an object:

```hcl
locals {
  services = {
    api    = { port = 8080, tier = "web",   regions = ["us-central1", "europe-west1"] }
    worker = { port = 9000, tier = "batch", regions = ["us-central1"] }
    web    = { port = 8443, tier = "web",   regions = ["europe-west1"] }
  }

  web_names = [for name, s in local.services : name if s.tier == "web"]   # filter
  ports     = { for name, s in local.services : name => s.port }          # map → map
  by_tier   = { for name, s in local.services : s.tier => name... }       # group
}
```

- Over a list or tuple, one symbol is the element (`for x in list`) and two are index and
  element (`for i, x in list`). Over a map or object, two symbols are key and value.
- `if` filters.
- In the object form, every key must be unique, or Terraform errors with
  `Duplicate object key`. Add `...` after the value to switch to **grouping mode**: values
  that share a key are collected into a list. `by_tier` above is
  `{ batch = ["worker"], web = ["api", "web"] }`.
- Maps and objects are iterated in **sorted key order**, not the order you wrote them.

**Flattening nested data** is the pattern you'll write most. Resources need one flat map,
keyed by something stable; input is usually nested. Build a list of small objects with
nested `for`s, `flatten` it, then turn it into a map:

```hcl
locals {
  service_regions = flatten([
    for name, s in local.services : [
      for r in s.regions : { key = "${name}/${r}", service = name, region = r, port = s.port }
    ]
  ])
  by_key = { for sr in local.service_regions : sr.key => sr }
}

resource "google_compute_firewall" "svc" {
  for_each = local.by_key
  name     = replace(each.key, "/", "-")
  network  = "default"
  allow {
    protocol = "tcp"
    ports    = [tostring(each.value.port)]
  }
}
```

`setproduct(a, b)` is the other tool: every combination of two lists, for when every
environment really does run in every region.

### for_each: why maps and sets, never lists

`for_each` gives each instance a **key**, and the key is part of the address
(`google_compute_firewall.svc["api/us-central1"]`). Terraform refuses a list because a
list's identity is its position, and positions shift when you insert or remove an element,
which is exactly the `count` problem f08 showed. Use:

- `toset(var.names)` when the elements are themselves unique strings.
- A map when each instance needs data as well as a name: `each.key` is the key and
  `each.value` the value.

Keys must be known at plan time. A key built from a value that only exists after apply (a
generated ID, a random suffix) fails with `Invalid for_each argument ... depends on resource
attributes that cannot be determined until apply`. Build keys from input, never from
results. Values (`each.value`) may be unknown; only keys may not.

### dynamic blocks

`for_each` repeats resources. A `dynamic` block repeats a **nested block** inside one
resource:

```hcl
variable "ingress" {
  type = list(object({ protocol = string, ports = list(string) }))
}

resource "google_compute_firewall" "edge" {
  name    = "edge"
  network = "default"

  dynamic "allow" {
    for_each = var.ingress
    content {
      protocol = allow.value.protocol    # the iterator is named after the block
      ports    = allow.value.ports
    }
  }
}
```

The AWS twin is `dynamic "ingress"` inside an `aws_security_group`. Two habits: use
`for_each = var.enabled ? [1] : []` to make a single optional nested block, and don't use
`dynamic` when the number of blocks is fixed; literal blocks are easier to read.

### locals

`locals` names an intermediate value. Use them to compute something once (a label map, a
name prefix, the flattened map above) and to give a complex expression a readable name.
A name can be defined once per module, across all `locals` blocks. Locals can refer to each
other, but not in a cycle.

```hcl
locals {
  labels = merge(var.extra_labels, {
    team        = var.team
    environment = var.env
    managed-by  = "terraform"
  })
}
```

On GCP these become `labels` (lowercase keys and values, 63 characters at most); on AWS,
`tags`. `merge` takes later arguments over earlier ones, so the module's mandatory keys
above win over anything a caller passes in `extra_labels`.

### Functions worth knowing

All functions are pure: they transform values and never change infrastructure. Try each in
`terraform console`.

| Function | What it does | Example |
|---|---|---|
| `merge(m1, m2, ...)` | combine maps or objects, later wins | labels and tags |
| `lookup(map, key, default)` | read a key with a fallback | per-env sizes |
| `try(expr, fallback, ...)` | first argument that doesn't error | optional attributes, `x[0].id` when `count` may be 0 |
| `can(expr)` | `true` if the expression doesn't error | inside `validation` |
| `coalesce(a, b, ...)` | first argument that isn't null or `""` | defaults |
| `flatten(list)` | flatten nested lists into one | nested `for` results |
| `setproduct(a, b)` | every combination | env × region |
| `cidrsubnet(prefix, newbits, num)` | carve the `num`th subnet with `newbits` more bits | subnet plans |
| `cidrsubnets(prefix, n1, n2, ...)` | consecutive subnets of different sizes | one VPC's tiers |
| `templatefile(path, vars)` | render a template file | config files, startup scripts |
| `jsonencode` / `yamlencode` | value → JSON / YAML | policies, Kubernetes manifests |
| `yamldecode` / `jsondecode` | text → value | read a YAML catalogue of services |

Notes:

- `cidrsubnet("10.0.0.0/8", 8, 3)` is `10.3.0.0/16`: 8 more bits gives `/16` blocks, and 3
  picks the fourth. Giving every region a fixed **index** in the input, instead of using
  its position in a list, keeps the plan stable when a region is added.
- `try` is for values that may legitimately be absent. Don't use it to hide a bug.
- YAML decoding follows YAML's rules: an unquoted `y`, `yes` or `on` can become `true`.
  Quote strings in YAML you feed to Terraform.
- Don't build JSON or YAML by string templating. Build the value and call `jsonencode`.

**Templates.** `templatefile("${path.module}/templates/app.conf.tftpl", { ... })` renders a
file with `${...}` interpolation and `%{ if }` / `%{ for }` directives. A `~` next to a
directive strips the whitespace (including the newline) on that side, which is how you stop
loops from leaving blank lines:

```
%{ for name, port in services ~}
${name}=${port}
%{ endfor ~}
```

Terraform 1.9 added `templatestring` for a template held in a string; `file()` reads a file
with no rendering at all.

### Variables: type constraints, optional attributes, validation

A variable's `type` is the first line of defence. Write the most specific type you can:

```hcl
variable "clusters" {
  description = "GKE clusters to create, keyed by name."
  type = map(object({
    region       = string
    node_count   = optional(number, 3)
    machine_type = optional(string, "e2-standard-4")
    labels       = optional(map(string), {})
  }))

  validation {
    condition = alltrue([
      for c in values(var.clusters) : c.node_count >= 1 && floor(c.node_count) == c.node_count
    ])
    error_message = "Each cluster's node_count must be a whole number of at least 1."
  }
  validation {
    condition     = alltrue([for name in keys(var.clusters) : can(regex("^[a-z][a-z0-9-]{0,39}$", name))])
    error_message = "Cluster names must be lowercase letters, digits and hyphens, starting with a letter."
  }
}
```

- `optional(T)` (Terraform 1.3+) lets the caller leave an attribute out; it becomes `null`.
  `optional(T, default)` fills in the default instead. Defaults apply at every level of
  nesting, so `optional(map(object({...})), {})` gives an empty map when the whole
  attribute is missing.
- A missing **required** attribute fails with `attribute "region" is required`, which
  Terraform reports for you. A wrong type fails with `a number is required` and the like.
- `validation` blocks run at plan time, before resources are planned. `condition` must be
  `true` for valid input; `error_message` is shown to the caller and must be a full
  sentence. Several blocks are allowed, and each one gives its own message, so write one
  rule per block.
- Before Terraform 1.9, a condition could refer only to its own variable. From 1.9 it can
  refer to other variables, locals and data sources too, so cross-variable rules
  ("`min_nodes` must not exceed `max_nodes`") no longer need a workaround.
- `number` accepts fractions. If you need a whole number, say so: `floor(x) == x`.
- `alltrue([for ... : <check>])` is the shape of almost every validation over a collection.
- `can(regex(...))` turns "the regex didn't match" (an error) into `false`.
- `nullable = false` stops a caller from passing an explicit `null` to override the
  default.

## Try it

Everything here runs without a provider. Work in an empty directory.

**1. Types and conversion.** Create `main.tf` with the `services` local from the
"for expressions" section, then:

```bash
echo 'type(["a", 1])' | terraform console
echo 'tolist(["a", 1])' | terraform console
echo 'toset(["b", "a", "b"])' | terraform console
echo '1 == "1"' | terraform console
```

Expect `tuple([string, number])`, `["a", "1"]` (converted), `["a", "b"]` (sorted, one
`b`) and `false`.

**2. Reshape.**

```bash
echo '[for name, s in local.services : name if s.tier == "web"]' | terraform console
echo '{ for name, s in local.services : s.tier => name... }' | terraform console
echo 'flatten([for name, s in local.services : [for r in s.regions : "${name}@${r}"]])' | terraform console
echo 'values(local.services)[*].port' | terraform console
echo 'local.services[*].port' | terraform console
```

The last one fails with `This object does not have an attribute named "port"`: splat on an
object treats it as a single value. The `values()` form works.

**3. Subnets.**

```bash
echo 'cidrsubnet("10.0.0.0/8", 8, 3)' | terraform console
echo 'cidrsubnets("10.4.0.0/16", 4, 4, 8)' | terraform console
```

Expect `10.3.0.0/16`, then `10.4.0.0/20`, `10.4.16.0/20` and `10.4.32.0/24`.

**4. The for_each error.** Add this to `main.tf`, run `terraform validate`, read the error,
then fix it with `toset()` and validate again:

```hcl
resource "terraform_data" "x" {
  for_each = ["a", "b"]
  input    = each.key
}
```

Expect `The given "for_each" argument value is unsuitable ... you have provided a value of
type tuple.` `terraform_data` is built into Terraform, so this needs no provider and no
`terraform init`.

**5. YAML surprise.**

```bash
echo 'yamldecode("answers: [x, y, n]")' | terraform console
```

`y` and `n` come back as `true` and `false`.

## Common mistakes

- **`for_each` over a list.** `Invalid for_each argument ... value of type tuple` (or `list of
  string`). Use `toset()` or build a map.
- **Keys built from apply-time values.** `Invalid for_each argument ... cannot be determined
  until apply`. Key by input data.
- **Duplicate keys in a `for` object.** `Duplicate object key`. Either the key isn't unique
  (combine more fields into it) or you meant grouping mode (`...`).
- **Expecting a map literal to be a `map`.** It's an `object`. Conditionals that return two
  differently shaped objects fail with `Inconsistent conditional result types`.
- **Typos in optional attributes.** `replcas = 3` is silently dropped by the object type and
  you get the default.
- **`number` used for a count without a whole-number check.** `2.5` passes the type and
  fails later, or worse, works.
- **Validating with `regex` instead of `can(regex(...))`.** A non-matching `regex` is an
  error, not `false`, so the message you wrote never shows.
- **Building JSON with heredocs.** One stray comma and the consumer breaks. Use
  `jsonencode`.

## AWS ↔ GCP

| Pattern | AWS | GCP |
|---|---|---|
| Key-value metadata | `tags` (mixed case allowed) | `labels` (lowercase, ≤63 chars) |
| Subnet per region/zone from one block | `aws_subnet` with `cidrsubnet(var.vpc_cidr, 8, i)` per AZ | `google_compute_subnetwork` per region (VPCs are global) |
| Repeated rule blocks | `dynamic "ingress"` in `aws_security_group` | `dynamic "allow"` in `google_compute_firewall` |
| Enable things by list | `for_each` over services for `aws_vpc_endpoint` | `for_each = toset(var.apis)` for `google_project_service` |
| Multi-region fan-out | provider alias per region | `region` argument per resource, or alias per project |

A GCP VPC is global and subnets are regional, so a per-region `for_each` over
`google_compute_subnetwork` inside one network is the normal shape. On AWS a VPC is
regional, so the same data usually fans out one level higher (a VPC per region).

## Check yourself

1. What is the type of `{ a = 1, b = "x" }`, and can it be passed to a variable of type
   `map(string)`?
2. Why does `for_each` accept a set of strings but not a list of strings?
3. Write a `for` expression that turns `{ api = { tier = "web" }, db = { tier = "data" } }`
   into `{ web = ["api"], data = ["db"] }`.
4. A variable has type `object({ name = string, size = optional(number, 10) })`. A caller
   passes `{ name = "x", szie = 20 }`. What happens?
5. Why give each region an explicit `index` for `cidrsubnet` instead of using its position in
   a list?
6. What's the difference between `try` and `can`, and where does each belong?

<details>
<summary>Answers</summary>

1. `object({ a = number, b = string })`. Yes: an object converts to a map if all values can
   convert to one type; `1` becomes `"1"`, so the result is `{ a = "1", b = "x" }`.
2. A for_each key is the instance's identity. A set's elements are unique strings, so each
   is a stable key. A list's identity is the position, which shifts when elements are added
   or removed, so Terraform refuses it rather than guess.
3. `{ for name, s in var.x : s.tier => name... }`. The `...` switches on grouping mode.
4. The object type drops the unknown `szie`; `size` gets its default `10`. No error. That's
   why typos in optional attributes are dangerous, and a reason to validate or to keep
   object types small.
5. Positions shift when a region is inserted or removed, which renumbers every later
   subnet and forces replacement. A fixed index is stable no matter what else changes.
6. `try` returns the first argument that evaluates without error; use it for optional
   values in expressions. `can` returns `true`/`false` for "does this evaluate"; use it in
   `validation` conditions. Neither should paper over a real bug.

</details>

## Practice more

- [drills/c10-terraform-count-to-foreach](../drills/c10-terraform-count-to-foreach/):
  onboard a new environment without rotating everyone's password (`count` → `for_each`).
- [drills/c7-terraform-invalid-for-each](../drills/c7-terraform-invalid-for-each/): the
  `for_each` key that isn't known at plan time.

## Further reading

- *Terraform in Depth* (Hafner): ch. 2 "Terraform HCL Components", ch. 4 "Expressions and
  Iterations".
- Expressions: <https://developer.hashicorp.com/terraform/language/expressions>
- Types and values: <https://developer.hashicorp.com/terraform/language/expressions/types>
- Type constraints and `optional`:
  <https://developer.hashicorp.com/terraform/language/expressions/type-constraints>
- `for` expressions: <https://developer.hashicorp.com/terraform/language/expressions/for>
- `dynamic` blocks: <https://developer.hashicorp.com/terraform/language/expressions/dynamic-blocks>
- `for_each`: <https://developer.hashicorp.com/terraform/language/meta-arguments/for_each>
- Input variable validation:
  <https://developer.hashicorp.com/terraform/language/values/variables#custom-validation-rules>
- Built-in functions: <https://developer.hashicorp.com/terraform/language/functions>
- Template strings and directives:
  <https://developer.hashicorp.com/terraform/language/expressions/strings>
