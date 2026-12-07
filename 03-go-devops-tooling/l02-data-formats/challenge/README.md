# l02 challenge: `mlint`, a manifest linter for multi-document YAML

**Type:** build to a contract. **Time:** 75-100 minutes.

Every week a deployment reaches the cluster with no resource limits, a floating `:latest`
image, or no owner label, and the on-call engineer spends the first ten minutes of an incident
working out whose service it is. The team wants a check in CI that reads the rendered
manifests (many objects per file, `---` separated), enforces a few rules, and prints a JSON
report another job can read. It also needs to convert manifests to a JSON `List` for a
downstream tool that only reads JSON.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o mlint . && ./mlint some-manifests.yaml
```

`work/` is a module, `example.com/mlint`, with a stub `main.go` at its root. The YAML library
`go.yaml.in/yaml/v3` is already **vendored** (`work/vendor/`), so everything builds offline.
Use it, and otherwise the standard library only. Don't add other modules: the grader builds
offline.

## Contract

### Usage

```
mlint [-config FILE] [-list] FILE...
```

Each `FILE` is a path, or `-` for standard input. At least one is required. Flags come before
the files.

### Documents

Each file is a YAML stream of one or more documents separated by `---`. A document that is
empty (nothing but whitespace, comments, or `null`) is **skipped**: it isn't counted, numbered
or linted. Every other document must be a mapping. Documents are numbered from `1` within each
file, counting only non-empty documents.

A file that can't be read, invalid YAML anywhere in a file, or a non-empty document that isn't
a mapping is a hard error: exit `2`, a message on stderr that names the file, and nothing on
stdout.

### Config

Without `-config`, these defaults apply:

```yaml
requiredLabels: ["app.kubernetes.io/name"]
allowLatestTag: false
skipKinds: []
```

`-config FILE` reads a YAML file with those keys. **Keys left out keep their default.** A
key that isn't one of these three is an error: exit `2` with a message on stderr that includes
the unknown key. A value of the wrong type (`requiredLabels: team`) is also an error, exit
`2`. A config that can't be read is exit `2` too.

### Rules (lint mode, the default)

Each finding has a `rule` and a `detail`:

| Rule | When | `detail` |
|---|---|---|
| `missing-field` | `apiVersion`, `kind` or `metadata.name` is missing, or is not a non-empty string | `apiVersion`, `kind` or `metadata.name` |
| `missing-label` | a label in `requiredLabels` is missing from `metadata.labels`, or its value is empty | the label key |
| `no-limits` | a container lacks `resources.limits.cpu` or `resources.limits.memory` | the container's `name` |
| `latest-tag` | a container's `image` has no tag or the tag `latest`, and is not pinned by digest (contains `@`). Skipped when `allowLatestTag` is true. | the container's `name` |

- A document with any `missing-field` finding gets no other findings.
- A document whose `kind` is in `skipKinds` gets no findings at all (it is still counted).
- **Containers** are the entries of `containers` and `initContainers` in the pod spec, which
  lives at `spec` for `Pod`; `spec.template.spec` for `Deployment`, `StatefulSet`,
  `DaemonSet`, `ReplicaSet` and `Job`; and `spec.jobTemplate.spec.template.spec` for
  `CronJob`. Other kinds have no containers.
- The **tag** of an image is the text after the last `:`, but only if that `:` comes after
  the last `/`. So `registry.example.com:5000/team/api` has **no** tag, and
  `registry.example.com:5000/team/api:1.4.2` has tag `1.4.2`.

The report is one JSON object on stdout:

```json
{
  "documents": 4,
  "findings": [
    {"file": "apps.yaml", "doc": 2, "kind": "Deployment", "name": "web", "rule": "no-limits", "detail": "nginx"}
  ]
}
```

- `documents` is the number of non-empty documents across all files.
- `file` is the argument exactly as given (`-` for stdin). `kind` and `name` are the
  document's values, or `""` when missing.
- `findings` is always an array (`[]` when there are none). Order doesn't matter.

Exit `0` when there are no findings, `1` when there is at least one.

### List mode (`-list`)

Instead of linting, print one JSON object on stdout:

```json
{"apiVersion": "v1", "kind": "List", "items": [ ...every non-empty document, as JSON, in input order... ]}
```

Each item is the document's full content converted to JSON (anchors and aliases resolved;
strings stay strings, numbers stay numbers, booleans stay booleans). Exit `0`. The hard errors
above still apply. Rules and config don't.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes about 15 seconds)
```

`verify.sh` builds `mlint` offline and runs it on hidden manifest fixtures: multi-document
files with empty documents, every workload kind, registry ports and digests, anchors and
aliases, configs with defaults, overrides, typos and wrong types, broken YAML, and input on
stdin. It compares findings as a set, `documents`, the `-list` output (as JSON values, not
text), stdout/stderr separation and exit codes.

## Rules

- No AI assistance. `go doc go.yaml.in/yaml/v3.Decoder` (run it inside `work/`),
  `go doc encoding/json.Encoder` and the tutorial are your references.
- Before running `verify.sh`, write a fixture with an empty document and a broken one, and
  check what your decoder loop does with each. Write it down in `MY-NOTES.md`.
- Don't edit `verify.sh` or `starter/`.
