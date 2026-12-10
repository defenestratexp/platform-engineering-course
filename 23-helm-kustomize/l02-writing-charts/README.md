# l02 Writing charts: templates, values, schemas and helpers

By the end you can write chart templates that render valid YAML for every input you allow,
explain how the template engine handles scope, whitespace and types, choose between
`default`, `required`, `tpl` and a values schema for each job, write named helpers that
keep names and labels correct, and know when `lookup` will and won't see the cluster.

## Why it matters on a platform team

A platform team's charts are an interface: a values file is the contract product teams
program against, often for dozens of services. A template bug ships to all of them at once,
and the worst ones don't fail. They render something valid and wrong: a feature flag that
can't be turned off, a name that's fine in dev and too long in prod, a typo in values that
silently means "use the default". Writing charts well is mostly about making wrong input
fail loudly and right input render exactly once, the same way, everywhere.

## Concepts

### What a template is

A chart's `templates/` directory holds Go `text/template` files plus Helm's function
library (most of it from the Sprig library). Everything outside `{{ }}` is copied through as
text. Everything inside is an **action**. Helm renders every file in `templates/` except:

- files whose names start with `_` (by convention `_helpers.tpl`): they hold named templates
  only, and are never sent to the cluster;
- `NOTES.txt`: rendered and printed after install/upgrade, never sent to the cluster;
- files under `templates/tests/` are rendered, but only `helm test` creates them (they carry a
  test hook annotation, see [l04](../l04-testing-charts/)).

The output is text that must then parse as YAML. The template engine knows nothing about YAML,
which is the root of most chart bugs: indentation, quoting and types are your job.

### The root object and scope

Templates see one object, `.` (dot). At the top of a file it holds:

| Field | Contents |
|---|---|
| `.Values` | the computed values (defaults + user input) |
| `.Release` | `Name`, `Namespace`, `IsInstall`, `IsUpgrade`, `Revision`, `Service` |
| `.Chart` | the `Chart.yaml` fields, capitalised: `.Chart.Name`, `.Chart.Version`, `.Chart.AppVersion` |
| `.Capabilities` | the cluster's Kubernetes version and API groups (Helm's built-in defaults under `helm template`) |
| `.Files` | non-template files in the chart: `.Files.Get "config/app.toml"`, `.Files.Glob` |
| `.Template` | the current file's `Name` and `BasePath` |

`with` and `range` **rebind dot** inside their block. Inside `{{ with .Values.ingress }}`, `.`
is the ingress map, so `.Release.Name` there is empty. Use `$`, which always means the root:

```yaml
{{- range .Values.extraPorts }}
- name: {{ .name }}
  port: {{ .port }}
  # $.Release.Name, not .Release.Name: dot is the list item here
  appProtocol: {{ printf "%s-%s" $.Release.Name .name | quote }}
{{- end }}
```

### Pipelines and argument order

`{{ .Values.tag | default .Chart.AppVersion | quote }}` passes each result as the **last**
argument of the next function. That's why Helm's functions take the data last:
`default DEFAULT VALUE`, `trunc 63 STRING`, `indent 4 TEXT`. Comparison and logic are prefix
functions, not operators: `{{ if and .Values.ingress.enabled (eq .Values.service.type "ClusterIP") }}`.

### Whitespace control

`{{-` trims all whitespace (including newlines) to its left; `-}}` trims to its right. The
dash needs a space after it: `{{-3}}` is the number minus three.

The idiom for inserting a block of YAML:

```yaml
    resources:
      {{- toYaml .Values.resources | nindent 6 }}
```

`{{-` eats the newline and spaces after `resources:`, then `nindent 6` adds a newline and
indents every line by six spaces. `indent` (without the `n`) doesn't add the leading
newline, so the first line lands wherever the action started. Getting this wrong renders
YAML that doesn't parse (`mapping values are not allowed in this context`) or, worse,
parses with the block nested under the wrong key.

To see what you actually produced, render with `helm template --debug`: on a YAML error it
prints the invalid output with line numbers. The line numbers refer to the **rendered** file,
not your template.

### Types: YAML will guess, so don't let it

Values arrive as typed data (string, number, bool, map, list). The template turns them back
into text, and the YAML parser guesses the type again. That round trip loses information:

| Value in values.yaml | Rendered unquoted | Parsed as |
|---|---|---|
| `tag: "1.10"` | `1.10` | the float 1.1 |
| `sha: "0123"` | `0123` | a number (83, to a YAML 1.1 parser, which reads it as octal) |
| `flag: "yes"` | `yes` | the boolean `true` |
| `debug: false` | `false` | the boolean `false`: invalid where Kubernetes expects a string, e.g. `env[].value` |

Rule: anything that is a string in the Kubernetes schema gets `| quote` (env values, annotation
and label values, ConfigMap data, image tags). Numbers that are numbers in the schema (ports,
replicas) stay unquoted. `toYaml` quotes strings when it must, which is why it's the right way
to pass whole maps and lists through.

### `default`, `empty`, and why `default` breaks booleans

`default X VALUE` returns `X` when `VALUE` is **empty**. Empty means: missing, `nil`, `""`,
`0`, `false`, an empty list or map. So:

```yaml
value: {{ .Values.enabled | default true }}     # false -> true. Always true.
```

`default` is for strings and maps where "empty" really means "not set". For booleans and
numbers where `false` and `0` are legitimate, either put the default in `values.yaml` (it's
the documented place for defaults anyway) or test for presence explicitly:

```yaml
{{- $enabled := true }}
{{- if hasKey .Values "enabled" }}{{ $enabled = .Values.enabled }}{{ end }}
```

### `required` and `fail`

`{{ required "image.repository is required" .Values.image.repository }}` stops the render with
that message when the value is empty. Use it for inputs with no sensible default.
`{{ fail "message" }}` stops unconditionally: useful inside an `if` that detects an impossible
combination (`ingress.tls.enabled` without `ingress.enabled`).

### Values schema: types and enums before rendering

A `values.schema.json` file (JSON Schema) next to `values.yaml` is checked against the
**computed** values on `install`, `upgrade`, `lint` and `template`, before rendering:

```json
{
  "$schema": "https://json-schema.org/draft-07/schema#",
  "type": "object",
  "properties": {
    "replicaCount": { "type": "integer", "minimum": 0 },
    "service": {
      "type": "object",
      "properties": {
        "type": { "enum": ["ClusterIP", "NodePort", "LoadBalancer"] }
      }
    }
  }
}
```

`--set replicaCount=three` now fails with an error naming `/replicaCount` instead of rendering
`replicas: three` and failing at the API server, or `--set service.type=Loadbalancer`
failing only on install. A schema catches types, enums, ranges, patterns and required keys.
It can't catch relationships that need logic ("tls needs a host"): that's `fail`. Because
the schema checks merged values, a default in `values.yaml` that violates it breaks every
render, including in CI and in GitOps tools.

### Named templates: `define`, `include`, and the context you pass

```yaml
{{- define "shop.fullname" -}}
{{- printf "%s-%s" .Release.Name .Chart.Name | trunc 63 | trimSuffix "-" }}
{{- end }}
```

`include "shop.fullname" .` renders it and returns a string you can pipe on
(`| nindent 4`, `| quote`). The older `template` action can't be piped, so prefer `include`.
The second argument becomes dot inside the helper: pass `.` (the root), not `.Values`,
or `.Release` and `.Chart` vanish inside it. To pass more than one thing, build a dict:
`include "shop.image" (dict "image" .Values.image "root" $)`.

Named templates are **global** across a chart and all its subcharts, and the last one
defined wins. Always prefix them with the chart name.

### Names and labels: 63 characters, and selectors that never change

Most Kubernetes object names must be DNS labels or subdomains, and label values are limited to
63 characters. Helm caps release names at 53 so that `[release]-[chart]` style names have some
room, but any suffix you add (`-config`, `-headless`, `-migrations`) can push past 63. Every
name helper should `trunc 63 | trimSuffix "-"`, and helpers that add a suffix should truncate
**before** adding it.

Split labels in two helpers:

- **selector labels** (`app.kubernetes.io/name`, `app.kubernetes.io/instance`): used in
  `spec.selector` and the pod template. A Deployment's selector is immutable, so these must
  never include anything that changes between releases (versions, chart versions, git SHAs).
- **common labels**: selector labels plus `helm.sh/chart`, `app.kubernetes.io/version`,
  `app.kubernetes.io/managed-by`. On metadata only.

`helm create` scaffolds exactly this structure. Start from it.

### `tpl`: values that contain templates

`tpl STRING CONTEXT` renders a string as a template. It lets users put template expressions
in values (`publicURL: "https://{{ .Release.Name }}.example.com"`) and is how charts let users
template whole config files they supply. Pass the root context (`tpl .Values.x .`) or the
expression can't see `.Release`. Use it sparingly: it hands template execution to whoever
writes values.

### `lookup`: reading the cluster while rendering

`lookup "v1" "Secret" "my-namespace" "my-secret"` returns the live object as a map
(`lookup "v1" "Pod" "ns" ""` returns a list in `.items`). It is how charts implement "generate
a password on first install, keep it on upgrades". But it returns an **empty map** whenever
Helm isn't talking to the API server: `helm template`, `--dry-run` (client), `helm lint`, and
every GitOps tool that renders with `helm template` (Argo CD does). A chart built around
`lookup` behaves differently in CI, in Argo CD and in a real install. Prefer designs that
don't need it: an external secret store, or a value supplied by the platform.

### NOTES.txt

Rendered like any template after install and upgrade, and stored in the release
(`helm get notes`). Use it to tell users how to reach what they just installed, with the
same helpers that named the objects. Hard-coding a name in NOTES that a helper computes
elsewhere gives users a command that fails.

### The values file is documentation

Every key a template reads should be in `values.yaml`, with a comment and a default (even
`""` or `{}`), and the schema should describe the type. Users read `helm show values`, not
your templates. Resist exposing every field as a value: past a point a chart becomes a worse
way to write YAML, and [l05](../l05-kustomize/) (patching rendered output) is the escape
hatch for the rare field you didn't expose.

## Try it

A scratch chart to break on purpose. No cluster needed until step 5.

```bash
cd "$(mktemp -d)" && mkdir -p lab/templates && cd lab
cat > Chart.yaml <<'EOF'
apiVersion: v2
name: lab
version: 0.1.0
EOF
cat > values.yaml <<'EOF'
debug: false
tag: 1.10
labels:
  team: payments
  tier: backend
url: "https://{{ .Release.Name }}.example.com"
EOF
cat > templates/cm.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}-lab
  labels:
    {{- toYaml .Values.labels | nindent 4 }}
data:
  debug-default: {{ .Values.debug | default true | quote }}
  debug-quoted: {{ .Values.debug | quote }}
  tag: {{ .Values.tag | quote }}
  url-raw: {{ .Values.url | quote }}
  url-tpl: {{ tpl .Values.url . | quote }}
EOF
helm template shop .
```

**1. Read the output.** `debug-default` is `"true"` although `debug` is `false`. `tag` is
`"1.1"`: the YAML parser read `1.10` in `values.yaml` as a number before any template ran.
Quote it in `values.yaml` (`tag: "1.10"`) and render again. `url-raw` has literal braces,
`url-tpl` says `https://shop.example.com`.

**2. Break the whitespace.** Change `{{- toYaml .Values.labels | nindent 4 }}` to
`{{ toYaml .Values.labels | indent 4 }}` and render with `--debug`:

```bash
helm template shop . --debug 2>&1 | head -20
```

**3. Add a schema.**

```bash
cat > values.schema.json <<'EOF'
{
  "type": "object",
  "properties": {
    "debug": { "type": "boolean" }
  }
}
EOF
helm template shop . --set-string debug=no
```

The error names `/debug`. Note `--set-string`: plain `--set debug=no` would pass the string
`no`, too, but `--set debug=false` passes a real boolean.

**4. Required values.** Add `owner: {{ required "owner is required" .Values.owner | quote }}`
under `data:` in `templates/cm.yaml` (indented like the other keys) and render: the error is
your message. Then `helm template shop . --set owner=me`.

**5. `lookup` with and without a cluster.**

```bash
cat > templates/ns.yaml <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}-lookup
data:
  kube-system-uid: {{ with lookup "v1" "Namespace" "" "kube-system" }}{{ .metadata.uid | quote }}{{ else }}"not found"{{ end }}
EOF
helm template shop . --set owner=me --show-only templates/ns.yaml
helm install shop . --set owner=me --dry-run=server --kube-context k3d-practice \
  | grep kube-system-uid
```

`helm template` says `not found`. The server-side dry run sees the real UID. Nothing was
installed.

**6. Look at the scaffold's helpers.** `helm create real && sed -n '1,80p' real/templates/_helpers.tpl`:
fullname with `trunc 63`, separate selector and common labels, a service account helper.

## Common mistakes

- **`default` on a boolean or a number that can legitimately be `false` or `0`.** The user's
  choice is ignored with no error.
- **Unquoted strings.** `value: 1.10`, `value: yes`, `value: false` in env vars: wrong values,
  or `cannot unmarshal bool into Go struct field EnvVar.value of type string` at install.
- **`indent` where you meant `nindent`, or a missing `{{-`.** `mapping values are not allowed
  in this context`, or a block silently nested under the wrong key.
- **`.Values` inside `range` or `with`.** Dot was rebound; use `$.Values`.
- **Passing `.Values` to `include`.** The helper can't see `.Release` or `.Chart`: names
  render as `-` or empty.
- **Names built with `printf` and no `trunc`.** Fine in dev, `must be no more than 63
  characters` with a long release name in prod.
- **Versions in selector labels.** The next upgrade fails with `field is immutable`.
- **Unprefixed `define` names.** A subchart's `labels` helper silently replaces yours.
- **A default in `values.yaml` that violates the schema.** Every render fails, everywhere.
- **Relying on `lookup`.** Different output under `helm template`, Argo CD, and a real install.

## AWS ↔ GCP

Templating is cloud-neutral. What changes is what the values carry:

| Value | GKE | EKS |
|---|---|---|
| Workload identity | ServiceAccount annotation `iam.gke.io/gcp-service-account: [gsa]@[project].iam.gserviceaccount.com` (or direct Workload Identity Federation principals, no annotation) | `eks.amazonaws.com/role-arn` annotation (IRSA), or nothing with EKS Pod Identity |
| Load balancer behaviour | Service annotations such as `networking.gke.io/load-balancer-type: "Internal"`; NEGs via `cloud.google.com/neg` | `service.beta.kubernetes.io/aws-load-balancer-*` annotations |
| Image registry | `[region]-docker.pkg.dev/[project]/[repo]/[image]` | `[account].dkr.ecr.[region].amazonaws.com/[image]` |

Expose these as maps (`serviceAccount.annotations`, `service.annotations`) rendered with
`toYaml`, not as one value per annotation. A schema with `additionalProperties: {"type": "string"}`
keeps them string-valued.

## Check yourself

1. What does `{{ .Values.replicas | default 2 }}` render when the user sets `replicas: 0`?
   How would you fix it?
2. Why does `{{ toYaml .Values.resources | indent 6 }}` usually break, when the same line with
   `{{-` and `nindent 6` works?
3. A chart's `values.schema.json` says `replicaCount` is an integer and `values.yaml` has
   `replicaCount: "2"`. What happens on `helm install`, and in an Argo CD Application using
   that chart?
4. Inside `{{ range .Values.hosts }}`, how do you get the release name, and why does
   `.Release.Name` not work?
5. Why should selector labels never contain `.Chart.Version`?
6. A chart generates a random password with `randAlphaNum` unless `lookup` finds an
   existing Secret. What happens in a GitOps tool that renders with `helm template`?

<details>
<summary>Answers</summary>

1. `2`: `0` is empty to `default`. Put the default in `values.yaml` instead and render
   `.Values.replicas` directly (or test `hasKey`).
2. `indent` doesn't start a new line, so the first line of the block is appended to the line
   the action is on, and without `{{-` the original newline and spaces are kept too. `{{-`
   removes them and `nindent` starts a fresh, correctly indented line.
3. Both fail at the schema check, before rendering: Helm validates the computed values,
   defaults included. In Argo CD the Application shows a manifest generation error.
4. `$.Release.Name`. `range` rebinds dot to the current element, so `.Release` is looked up
   on the element and is empty.
5. Deployment (and StatefulSet, DaemonSet) selectors are immutable. Any label that changes
   between releases makes the next upgrade fail with `field is immutable`.
6. `lookup` returns nothing, so every render generates a new password: the Secret changes on
   every sync, and the app's credentials rotate (or break) constantly.

</details>

## The challenge

[challenge/README.md](challenge/README.md): six bug reports against a shared chart: a
feature flag that can't be turned off, a whitespace bug, a template value that isn't
rendered, names too long for long release names, values typos that should fail at render
time, and install notes that name the wrong Service.

## Further reading

- _Learning Helm_ (Butcher, Farina & Dolitsky), ch. 4 "Building a Chart" (layout, values,
  `helm create`) and ch. 5 "Developing Templates" (actions, scope, pipelines, whitespace,
  named templates, `lookup`, debugging); ch. 6 for `values.schema.json`.
- _Production Kubernetes_ (Rosso, Lander, Brand & Harris), ch. 16 "Platform Abstractions"
  (a values file as the interface you offer developers).
- Helm docs: [Chart template guide](https://helm.sh/docs/chart_template_guide/),
  [Template function list](https://helm.sh/docs/chart_template_guide/function_list/),
  [Schema files](https://helm.sh/docs/topics/charts/#schema-files),
  [Chart best practices](https://helm.sh/docs/chart_best_practices/).
- Kubernetes: [Object names and IDs](https://kubernetes.io/docs/concepts/overview/working-with-objects/names/),
  [Recommended labels](https://kubernetes.io/docs/concepts/overview/working-with-objects/common-labels/).
