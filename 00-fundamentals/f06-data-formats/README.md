# f06 Data formats: YAML, JSON, jq and yq

By the end you can read YAML the way a parser reads it, predict where it will surprise you,
and pull any answer out of `kubectl -o json` or a Helm values file with one jq, yq or
JSONPath expression.

## Why it matters on a platform team

Almost every artifact you touch is YAML or JSON: manifests, Helm values, CI pipelines, Argo CD
applications, Terraform plan output, cloud CLI output. Two habits pay off every day. The first
is knowing what the parser will do with a value before you ship it, because a YAML surprise
becomes an outage at deploy time. The second is answering questions about live state with a
filter instead of scrolling through output by eye.

## Concepts

### YAML is a data model with a friendly syntax

A YAML file describes three kinds of node:

- **Scalars**: single values. `3`, `true`, `hello`, `"hello"`.
- **Mappings**: key/value pairs (a dict or object). `name: web`.
- **Sequences**: ordered lists. Each item starts with `-`.

The parser reads the text, builds a tree of those nodes, and gives each scalar a **type** (a
*tag*: string, int, float, bool, null). The program that asked for the data only ever sees the
tree. Comments, quoting style and indentation are gone by then.

That last point matters. Kubernetes does not "read YAML". `kubectl` converts your YAML to JSON
on the client, and the API server only ever receives JSON (or protobuf). Any YAML feature
that has no JSON equivalent (comments, anchors) is resolved or dropped before the request
leaves your machine.

### Indentation is structure

Nesting is shown only by indentation, and only spaces are allowed (a tab is an error). The
rule is "deeper than the parent", not "exactly two spaces", so these two are the same:

```yaml
spec:
  containers:
  - name: app          # list item at the same column as its key: allowed
    image: nginx
```

```yaml
spec:
  containers:
    - name: app        # list item indented further: also allowed
      image: nginx
```

The mistake that bites is a key that drifts one level out. Here `image` belongs to the
mapping above it, not to the container, because it lines up with `containers`:

```yaml
spec:
  containers:
    - name: app
  image: nginx         # now spec.image, which does not exist
```

`kubectl apply` reports this as `unknown field "spec.image"` (strict field validation, on by
default since Kubernetes 1.27). Older tooling silently dropped the field.

### Scalars are typed by how they look

An unquoted scalar is typed by matching it against patterns. Quoted scalars are always
strings. Most bugs live in the gap between what a value *means* to you and what it *looks
like* to the parser. Two versions of the YAML spec are in use, and they disagree:

| You write | YAML 1.1 parser (go-yaml v2, PyYAML, Kubernetes and Helm) | YAML 1.2 core schema |
|---|---|---|
| `country: NO` | boolean `false` | string `"NO"` |
| `enabled: yes`, `on`, `off`, `y` | boolean | string |
| `mode: 0644` | int 420 (octal) | int 644 |
| `version: 1.10` | float `1.1` | float `1.1` |
| `zip: 01234` | int 668 (octal) | int 1234 |
| `id: 1e3` | string | float 1000 |
| `value: ~` or `value:` | null | null |

Kubernetes and Helm parse manifests with a YAML 1.1 style parser (`sigs.k8s.io/yaml`, which
wraps go-yaml), so the left column is what bites in manifests. Practical consequences:

- An environment variable `value: yes` fails with an error like
  `cannot unmarshal bool into Go struct field EnvVar.value of type string`. Quote it.
- `version: 1.10` arrives as `1.1`. Quote every version string.
- `defaultMode: 0644` on a Secret volume works *because* of octal parsing: it becomes 420. In
  JSON you have to write `420`.
- The **Norway problem**: a list of country codes containing `NO` turns one entry into
  `false`.

The rule that avoids all of it: **quote any string that could look like something else.**

### Block scalars: multi-line strings

Config files embedded in a ConfigMap, scripts in a CI job and certificates are all multi-line
strings. YAML has two block styles:

- `|` (**literal**) keeps every newline.
- `>` (**folded**) joins lines with spaces; a blank line becomes a newline.

A **chomping indicator** after the style controls the final newline:

| Header | Trailing newlines |
|---|---|
| `\|` (clip, default) | exactly one |
| `\|-` (strip) | none |
| `\|+` (keep) | all of them |

```yaml
script: |
  set -e
  echo one
token: |-
  abc123
```

`script` is `"set -e\necho one\n"`. `token` is `"abc123"`. The difference matters: a token or
password stored with a stray newline fails authentication, and it is invisible when printed.

### Anchors, aliases and merge keys

An **anchor** (`&name`) labels a node, an **alias** (`*name`) refers back to it, and the
**merge key** (`<<`) copies a mapping's keys into another mapping. Keys written next to the
merge win over merged ones:

```yaml
defaults: &defaults
  replicas: 2
  enabled: true
api:
  <<: *defaults
  replicas: 3        # overrides the merged value
```

`api` is `{replicas: 3, enabled: true}`. Four things to know:

1. The parser resolves all of this. The consumer sees plain copies. `kubectl` sends no
   anchors to the API server.
2. The merge key belongs to YAML 1.1. Many 1.2 tools still support it, but not all, and some
   formatters rewrite or reject it.
3. Put `<<` first in the mapping. Some tools let merged values win over keys written
   *before* the merge; recent mikefarah yq versions do this unless you pass
   `--yaml-fix-merge-anchor-to-spec`, and print a warning about it.
4. The `defaults` key itself is still in the data. In a Kubernetes manifest that is an
   `unknown field` error. In Helm values it is just an unused key.

### Multi-document files

`---` on its own line starts a new document. One file can hold a Deployment, a Service and a
ConfigMap. `kubectl apply -f` sends each document as its own object. Filters see them as a
stream, so a yq expression runs once per document unless you ask it to evaluate them all
together (`yq eval-all`, short `yq ea`).

### JSON: the strict subset

JSON is (nearly) a subset of YAML 1.2: double-quoted strings, numbers, `true`, `false`, `null`,
objects and arrays. It has no comments, no trailing commas and no anchors. Two things to keep
in mind:

- Many JSON tools store numbers as 64-bit floats, so integers above 2^53 lose precision. jq
  1.7 and later keeps the original digits of a number it doesn't change; older versions
  round them.
- Key order carries no meaning. Never write a check that depends on it; `jq -S` sorts keys
  when you need a stable form.

### jq: a pipeline of filters

A jq program is a **filter**: it takes one JSON value in and produces zero or more values out.
Filters chain with `|`, just like a shell pipeline, except what flows is JSON values, not
lines.

| Filter | Meaning |
|---|---|
| `.` | the input, unchanged |
| `.metadata.name` | a field |
| `.items[]` | each element of an array, as separate outputs |
| `.items[0]`, `.items[-1]` | one element |
| `select(cond)` | pass the input through only if `cond` is true |
| `map(f)` | `[.[] \| f]` |
| `{name: .metadata.name}` | build an object |
| `[ ... ]` | collect outputs into an array |
| `a // b` | `a`, unless it is `null`, `false` or produces nothing; then `b` |
| `.x?` and `[]?` | don't error if the input has the wrong type |
| `length`, `keys`, `add`, `unique`, `sort_by(f)`, `group_by(f)` | the usual suspects |
| `to_entries`, `from_entries`, `with_entries(f)` | convert objects to `{key, value}` lists and back |
| `. as $x`, `--arg n v` then `$n` | variables; `--arg` passes a shell value in safely, as a string |

Flags you will use constantly: `-r` prints strings raw (no quotes), `-c` prints compact one
line per value, `-e` sets the exit status from the last output (useful in scripts), `-S`
sorts keys.

The idea that makes jq click: **`[]` produces many values, `[ ... ]` collects them back into
one.** Most "why do I get five separate numbers" puzzles are a missing pair of brackets.

### yq: jq's syntax for YAML

`yq` here means **mikefarah yq v4** (a Go binary). A different tool with the same name, a
Python wrapper around jq, has different flags. Check with `yq --version`.

mikefarah yq uses jq-like expressions, reads YAML, JSON and more, and keeps comments and
formatting when it edits a file in place (`-i`). A few differences from jq to remember:

- Output is YAML by default. `-o=json` (or `-o json`) gives JSON.
- `explode(.)` resolves anchors, aliases and merge keys. Without it you may read the alias
  instead of the value.
- `tag` returns the node's type (`!!str`, `!!bool`, `!!int` ...), which is exactly what you
  need to tell `true` from `"true"`.
- `select(.kind == "Service")` filters documents in a multi-document file.
- `eval-all` / `ea` loads every document (and every file) before evaluating, for
  cross-document work.

### JSONPath in kubectl

`kubectl` has its own small query language, JSONPath, for when jq isn't installed or you want
a single field:

```bash
kubectl get pods -o jsonpath='{.items[*].metadata.name}'
kubectl get pods -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.nodeName}{"\n"}{end}'
kubectl get nodes -o jsonpath='{.items[*].status.conditions[?(@.type=="Ready")].status}'
```

It is less powerful than jq: no arithmetic, no grouping, limited filters. Use it for
extraction, jq for anything with logic. `-o custom-columns=NAME:.metadata.name,NODE:.spec.nodeName`
uses the same paths to build a table.

## Try it

You need `jq` and mikefarah `yq` v4. Work in an empty directory.

**1. Watch YAML 1.1 typing happen.** Let kubectl parse a manifest and show you the JSON it
would send. `--dry-run=client` sends nothing to the cluster:

```bash
cat > env.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: typing-demo
data:
  country: NO
EOF
kubectl create --dry-run=client -o json -f env.yaml
```

Look at `data`: it says `"country": false`. The client converted the YAML without complaint;
nothing on the client checks that ConfigMap values are strings. If you have a cluster, ask
the API server instead (`--dry-run=server` still persists nothing):

```bash
kubectl create --dry-run=server -o json -f env.yaml
```

Expect `cannot unmarshal bool into Go struct field ConfigMap.data of type string`. Quote it
(`country: "NO"`) and both commands print the object with the string `"NO"`.

**2. See how yq types the same values.** yq follows YAML 1.2 more closely, so it disagrees
with Kubernetes:

```bash
printf 'a: NO\nb: yes\nc: "true"\nd: true\ne: 1.10\n' > types.yaml
yq '.[] |= tag' types.yaml
```

Expect `a` and `b` as `!!str`, `c` as `!!str`, `d` as `!!bool`, `e` as `!!float`. The same
file means different things to different tools. That is the whole argument for quoting.

**3. Block scalars and chomping.**

```bash
printf 'clip: |\n  hello\n\nstrip: |-\n  hello\nkeep: |+\n  hello\n\n' > blocks.yaml
yq -o=json '.' blocks.yaml
```

Expect `"hello\n"`, `"hello"` and `"hello\n\n"`.

**4. Anchors and merges.**

```bash
cat > anchors.yaml <<'EOF'
base: &base
  replicas: 2
  enabled: true
api:
  <<: *base
  replicas: 3
EOF
yq -o=json 'explode(.) | .api' anchors.yaml
```

Expect `"enabled": true` and `"replicas": 3`. yq may also print a warning about
`--yaml-fix-merge-anchor-to-spec` on stderr; it is harmless here because `<<` comes first.

**5. jq over a pod list.** Use a live cluster if you have one (`kubectl get pods -A -o json`),
or the fixture in this lesson's challenge:

```bash
P=challenge/fixtures/pods.json
jq '.items | length' "$P"
jq -r '.items[] | [.metadata.name, .status.phase] | @tsv' "$P"
jq '[.items[] | {name: .metadata.name, node: (.spec.nodeName // "unscheduled")}]' "$P"
jq '.items | group_by(.status.phase) | map({phase: .[0].status.phase, count: length})' "$P"
jq -r --arg app cart '.items[] | select(.metadata.labels.app == $app) | .metadata.name' "$P"
```

Read each one aloud as a pipeline before you run it, and say what you expect.

**6. A multi-document file.**

```bash
printf 'kind: Service\nmetadata: {name: a}\n---\nkind: Deployment\nmetadata: {name: b}\n' > multi.yaml
yq 'select(.kind == "Deployment") | .metadata.name' multi.yaml
yq ea '[.metadata.name]' multi.yaml
```

The first runs per document and prints `b`. The second loads both documents first and
builds one list.

## Common mistakes

- **Unquoted look-alikes.** `NO`, `yes`, `on`, `1.10`, `0755`, `012345`. Error text from
  Kubernetes: `cannot unmarshal bool into Go struct field ... of type string` or
  `cannot unmarshal number into Go struct field ... of type string`. In Helm, a value that
  quietly changed type, which you only spot in the rendered output (`helm template`).
- **A string that is truthy in a template.** Helm's `if` treats any non-empty string as true,
  so `enabled: "false"` enables the feature.
- **Tabs.** `found character that cannot start any token`.
- **Drifted indentation.** `unknown field "spec.image"`, or a key that silently moves to the
  wrong parent with tools that don't validate.
- **`jq .items[].metadata.name` unquoted in the shell.** The shell may glob `[]`. Always single
  quote jq programs.
- **Iterating when you meant to collect.** `jq '.items[].spec.nodeName | length'` prints the
  length of each *string*. You wanted `[.items[].spec.nodeName] | length`.
- **`null` from a typo.** jq returns `null` for a field that doesn't exist, so `.metdata.name`
  gives `null`, not an error. Use `-e` in scripts so a `null` result fails the step.
- **The wrong yq.** `Error: unknown command` or odd flag errors usually mean the Python yq.
- **Locale-dependent sorting.** `sort` orders by the current locale; jq's `sort` orders by
  codepoint. Use `LC_ALL=C sort` when the order must be the same everywhere.

## Check yourself

1. You write `replicas: 010` in a Deployment. How many replicas do you get, and why?
2. Why does `kubectl` never send YAML anchors to the API server?
3. A Secret's `data` value was produced from a `|` block scalar and authentication fails. What
   is the likely cause, and which header would have avoided it?
4. What is the difference between `jq '.items[] | .metadata.name'` and
   `jq '[.items[] | .metadata.name]'`?
5. How would you tell, with yq, whether `enabled` is the boolean `true` or the string `"true"`?
6. When would you reach for kubectl JSONPath instead of jq?

<details>
<summary>Answers</summary>

1. Eight. Kubernetes parses YAML with 1.1 rules, where a leading zero means octal, so `010`
   is 8. Quoting doesn't help here (the field is an integer); write `10`.
2. kubectl converts the YAML to JSON before the request. Anchors, aliases and merge keys are
   resolved into plain values during parsing, and JSON has no syntax for them.
3. The literal block keeps one trailing newline by default (clip), so the value ends in
   `\n`. `|-` (strip) removes it. For Secrets created from files, the file's final newline
   causes the same problem.
4. The first produces one output per pod (a stream of strings). The second collects them into
   a single array, which you can then pass to `length`, `sort` or `unique`.
5. `yq '.path.to.enabled | tag' file.yaml` prints `!!bool` or `!!str`. Combine it in a
   `select` when filtering.
6. When jq isn't available (a minimal jump host, a container), or when you need a single field
   or a quick table (`custom-columns`). Anything with grouping, counting or joins goes to jq.

</details>

## Further reading

- *Cloud Native DevOps with Kubernetes* (Arundel & Domingus), ch. 7 "Kubernetes Power
  Tools": kubectl output formats, JSONPath and jq.
- YAML 1.2.2 specification, sections on block scalars and the core schema:
  <https://yaml.org/spec/1.2.2/>
- The YAML 1.1 boolean type, the source of the Norway problem: <https://yaml.org/type/bool.html>
- jq manual: <https://jqlang.org/manual/>
- mikefarah yq documentation (operators, `explode`, `tag`, `eval-all`):
  <https://mikefarah.gitbook.io/yq/>
- kubectl JSONPath support: <https://kubernetes.io/docs/reference/kubectl/jsonpath/>
