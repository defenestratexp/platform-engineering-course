# l02 Data formats: streaming JSON, YAML (and which YAML), CSV, strict decoding

By the end you can stream JSON in constant memory, defer decoding of polymorphic payloads with
`json.RawMessage`, pick the right YAML library for a job and explain how the two common ones
differ, read Kubernetes-style multi-document YAML, make decoding fail on unknown keys, and
read and write CSV that survives real-world quoting.

## Why it matters on a platform team

Platform work is mostly moving structured data between systems: manifests and Helm values in
YAML, API responses and `kubectl -o json` and `terraform show -json` in JSON, inventory and
cost exports in CSV. A linter that silently ignores `replcias: 3`, a converter that turns a
64-bit ID into a float, or a script that splits CSV on commas and corrupts a quoted field are
bugs that pass review and break things later.

## Concepts

### JSON as a stream: `Decoder` and `Encoder`

`json.Unmarshal` needs the whole input in memory. `json.NewDecoder(r)` reads from an
`io.Reader` as it goes, which matters for HTTP bodies, log exports and anything large.

**Many values in a row** (newline-delimited JSON, also called NDJSON or JSON Lines):

```go
dec := json.NewDecoder(r)
for {
	var ev Event
	err := dec.Decode(&ev)
	if errors.Is(err, io.EOF) {
		break // clean end of input
	}
	if err != nil {
		return fmt.Errorf("event at byte %d: %w", dec.InputOffset(), err)
	}
	handle(ev)
}
```

`Decode` doesn't care about newlines: it reads exactly one JSON value per call, so it also
handles values separated by spaces or spread over several lines.

**One huge array** (`[{...},{...},...]`) is a single value, so a plain `Decode` would load it
all. Walk into it with tokens instead:

```go
if _, err := dec.Token(); err != nil { // consumes the opening '['
	return err
}
for dec.More() { // true while there is another element before ']'
	var ev Event
	if err := dec.Decode(&ev); err != nil {
		return err
	}
	handle(ev)
}
if _, err := dec.Token(); err != nil { // consumes the closing ']'
	return err
}
```

Memory now stays at one element, however big the array is.

**Writing.** `json.NewEncoder(w).Encode(v)` writes one value followed by a newline, which is
exactly NDJSON. `enc.SetIndent("", "  ")` pretty-prints. `enc.SetEscapeHTML(false)` stops it
rewriting `<`, `>` and `&` as `<` and friends, which is what you want when the output is
not going into an HTML page.

### Deferring a decision: `json.RawMessage`

Many payloads are an envelope whose `spec` shape depends on a `kind` field. Decode the
envelope first and keep the variable part as raw bytes:

```go
type Envelope struct {
	Kind string          `json:"kind"`
	Spec json.RawMessage `json:"spec"` // the bytes, untouched, decoded later
}

var env Envelope
if err := json.Unmarshal(data, &env); err != nil {
	return err
}
switch env.Kind {
case "Alert":
	var a AlertSpec
	err = json.Unmarshal(env.Spec, &a)
case "Silence":
	var s SilenceSpec
	err = json.Unmarshal(env.Spec, &s)
default:
	err = fmt.Errorf("unknown kind %q", env.Kind)
}
```

`RawMessage` also works when encoding: the bytes are copied into the output as they are,
which lets you pass through a part of a document you don't understand without losing
anything.

### Strict decoding

By default, `encoding/json` **ignores** keys that don't match a struct field. For input from
an API that adds fields over time, that is what you want. For **config written by people**,
it hides typos: `{"replcias": 3}` decodes without error and `Replicas` stays `0`.

```go
dec := json.NewDecoder(r)
dec.DisallowUnknownFields()
if err := dec.Decode(&cfg); err != nil {
	return err // json: unknown field "replcias"
}
if dec.More() {
	return errors.New("config: unexpected data after the first JSON value")
}
```

The `More` check catches a second object pasted after the first, which `Decode` alone would
never look at.

Two other defaults to know: decoding into `map[string]any` turns every number into
`float64` (an ID above 2^53 silently loses digits; `dec.UseNumber()` keeps it as a
`json.Number` string), and field names match **case-insensitively** (`"REPLICAS"` fills
`Replicas`).

Strictness has a deployment cost. If the config gains a new key before every binary that
reads it knows that key, the old binaries refuse to start. Roll out the code that understands
a field first, then the config that uses it.

### YAML in Go: two libraries, two behaviours

The standard library has no YAML. Two packages cover nearly all Go code you'll meet:

**go-yaml** (`go.yaml.in/yaml/v3`). This is the YAML project's maintained continuation of the
widely used `gopkg.in/yaml.v3`, which was archived in 2025; the API is identical, so code moves
between them by changing the import path. It parses YAML itself, reads `yaml:"..."` struct
tags, and offers a node API (`yaml.Node`) that keeps comments and key order, so you can edit a
file and write it back with its comments intact.

**`sigs.k8s.io/yaml`** is what Kubernetes, `client-go` and most controllers use. It converts
the YAML to JSON first and then calls `encoding/json`. Consequences:

| | go-yaml v3 | `sigs.k8s.io/yaml` |
|---|---|---|
| Struct tags it reads | `yaml:"name"` | `json:"name"` (so Kubernetes API types work unchanged) |
| Untagged field `MaxSurge` | key `maxsurge` (lower-cased) | key `MaxSurge` (JSON rules) |
| Numbers into `any` | `int` or `float64` | always `float64` |
| `2024-01-01` unquoted, into `any` | a `time.Time` | a string |
| `on`, `yes`, `no` unquoted, into `any` | strings (YAML 1.2) | booleans (YAML 1.1 rules) |
| Strict mode | `dec.KnownFields(true)` | `yaml.UnmarshalStrict` (also rejects duplicate keys) |
| Multi-document input | `Decoder` loop | no; split the stream first |
| Comments and key order | kept with `yaml.Node` | lost |

Rule of thumb: when the data is a Kubernetes object, or a Go type that already has `json`
tags, use `sigs.k8s.io/yaml`. When you need multi-document streams, comment-preserving edits
or YAML-specific behaviour, use go-yaml. Don't mix the two on one type: a struct with only
`json` tags decoded by go-yaml silently drops every camel-case key.

### Multi-document YAML

`kubectl apply -f` accepts one file with many objects separated by `---`. With go-yaml:

```go
dec := yaml.NewDecoder(r)
for i := 1; ; i++ {
	var obj map[string]any
	err := dec.Decode(&obj)
	if errors.Is(err, io.EOF) {
		break
	}
	if err != nil {
		return fmt.Errorf("document %d: %w", i, err)
	}
	if obj == nil {
		continue // an empty document: "---" followed by nothing, or only comments
	}
	// obj["kind"], obj["metadata"] ...
}
```

Things that catch people:

- An empty document (two `---` in a row, a trailing `---`, a document holding only comments)
  decodes **without error** into a `nil` map. Skip it, don't report it as broken.
- A syntax error stops the decoder: there is no reliable way to resynchronise and read the
  next document. Report the error (with its line number) and stop.
- Nested values decoded into `any` come back as `map[string]any` and `[]any`. Reaching
  `spec.template.spec.containers` means a type assertion at every level; write a small
  helper that returns `nil, false` at the first missing or wrongly typed step.
- Anchors and aliases (`&defaults`, `*defaults`) are resolved by the decoder. Your code sees
  the expanded value.

### YAML 1.1 versus 1.2 surprises

YAML 1.1 (go-yaml v2, PyYAML, many older tools) treats `yes`, `no`, `on` and `off` as
booleans and `0755` as octal: the classic case is a country code `NO` becoming `false`. go-yaml
v3 follows YAML 1.2, where those are strings unless the target field is a `bool`, while
`sigs.k8s.io/yaml` still applies the 1.1 rules. Different tools in one pipeline, even two Go
libraries, can therefore disagree about the same file. When a value must be a
string, quote it.

### Strict YAML

```go
dec := yaml.NewDecoder(r)
dec.KnownFields(true)
if err := dec.Decode(&cfg); err != nil {
	return err // yaml: unmarshal errors:\n  line 3: field replcias not found in type main.Config
}
```

A handy pattern for config with defaults: fill a struct with the default values, then decode
into it. Keys present in the file overwrite their field; keys left out keep the default.

### CSV with `encoding/csv`

`strings.Split(line, ",")` breaks the moment a field contains a comma, a quote or a newline,
all of which RFC 4180 CSV allows inside double quotes. The `encoding/csv` package handles them:

```go
r := csv.NewReader(f)
r.FieldsPerRecord = 4 // every record must have 4 fields (0 = "same as the first record", -1 = any)
for {
	rec, err := r.Read()
	if errors.Is(err, io.EOF) {
		break
	}
	if err != nil {
		return err // record on line 7: wrong number of fields
	}
	line, _ := r.FieldPos(0)
	fmt.Println(line, rec)
}
```

Writing is buffered: nothing reaches the file until `Flush`, and write errors only show up
afterwards through `Error`:

```go
w := csv.NewWriter(out)
for _, h := range hosts {
	w.Write([]string{h.Name, h.Region, strconv.Itoa(h.CPUs)})
}
w.Flush()
if err := w.Error(); err != nil {
	return err
}
```

`csv.Writer` quotes fields that need it, so a hostname list containing `"db,primary"` round
trips correctly.

## Try it

A small multi-document reader with go-yaml, run against a file with an empty document, an
alias and a timestamp:

```bash
mkdir -p /tmp/fmttry && cd /tmp/fmttry && go mod init example.com/fmttry
go get go.yaml.in/yaml/v3
cat > in.yaml <<'EOF'
# comment before the first document
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: defaults
  labels: &common
    team: payments
data:
  region: NO
  enabled: on
  created: 2024-01-01
---
# nothing here
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: copy
  labels: *common
EOF
cat > main.go <<'EOF'
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"

	"go.yaml.in/yaml/v3"
)

func main() {
	dec := yaml.NewDecoder(os.Stdin)
	for i := 1; ; i++ {
		var obj map[string]any
		err := dec.Decode(&obj)
		if errors.Is(err, io.EOF) {
			return
		}
		if err != nil {
			fmt.Fprintln(os.Stderr, "document", i, err)
			os.Exit(1)
		}
		if obj == nil {
			fmt.Println(i, "empty, skipped")
			continue
		}
		if data, ok := obj["data"].(map[string]any); ok {
			for k, v := range data {
				fmt.Printf("%d data.%s = %v (%T)\n", i, k, v, v)
			}
		}
		js, err := json.Marshal(obj)
		fmt.Println(i, string(js), err)
	}
}
EOF
go run . < in.yaml
```

Expect document 1 to show `region = NO (string)`, `enabled = on (string)` and `created` as a
`time.Time`, then its JSON (where the date has become `"2024-01-01T00:00:00Z"`), document 2
reported as empty, and document 3 with the `team: payments` label copied in through the
alias. Then:

1. Break the indentation of one line in document 3 and run again. Read the error: it names
   a line, and documents after it are never reached.
2. Decode document 1 into a struct with `KnownFields(true)` that has no `Data` field, and
   read the error.
3. Change `created: 2024-01-01` to `created: "2024-01-01"`. What type is it now?

`rm -rf /tmp/fmttry` when done.

## Common mistakes

- **Treating an empty YAML document as an error** (or crashing on the `nil` map it decodes
  to).
- **`json` tags on a type decoded with go-yaml**, or `yaml` tags with `sigs.k8s.io/yaml`: keys
  silently don't match, and fields stay at their zero value.
- **Unchecked type assertions** on nested `map[string]any`: `panic: interface conversion:
  interface {} is nil, not map[string]interface {}` on the first manifest without that key.
- **Lenient decoding of hand-written config**: typos are ignored instead of reported.
- **Large integers into `any`** via `encoding/json` or `sigs.k8s.io/yaml`: they become
  `float64` and lose precision.
- **`defer w.Flush()` on a `csv.Writer`** without checking `w.Error()`: a failed write goes
  unnoticed.
- **`csv.Reader` with the default `FieldsPerRecord`** on a ragged file: the first record sets
  the expected count and later records fail with `wrong number of fields`.

## Check yourself

1. A 3 GB file holds one JSON array of events. How do you process it without loading it,
   and which `Decoder` methods do you use?
2. Your Go type for a custom resource has only `json` tags. Which YAML library should read
   it, and what happens if you use the other one?
3. A multi-document YAML file ends with `---`. What does a go-yaml `Decoder` return for that
   last document, and what should your loop do?
4. How do you make go-yaml reject an unknown key, and what operational risk does that add?
5. Why does `strings.Split(line, ",")` fail on real CSV? Give an input.
6. When is `json.RawMessage` the right field type?

<details>
<summary>Answers</summary>

1. Wrap the file in `json.NewDecoder`, call `Token()` to consume `[`, loop `for dec.More()`
   decoding one element per `Decode`, then `Token()` for `]`. Only one element is in memory.
2. `sigs.k8s.io/yaml`, which converts to JSON and uses `encoding/json`, so it reads `json`
   tags. go-yaml would ignore the `json` tags and match lower-cased field names, so
   camel-case keys like `maxSurge` silently stay empty.
3. It decodes an empty document without error, into a `nil` map (or zero value), and the next
   call returns `io.EOF`. Skip `nil` documents rather than reporting them.
4. `dec.KnownFields(true)` before `Decode`. Risk: a config that uses a new key breaks every
   binary that doesn't know it yet, so code must roll out before config.
5. Fields can be quoted and contain commas, quotes and newlines: `web1,"Rack 4, row B",eu-west`
   splits into four pieces instead of three. Use `encoding/csv`.
6. When part of a payload must be decoded later, after you've read a discriminator such as
   `kind`, or passed through unchanged without your program understanding it.

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 5, "Using Common Data Formats".
- *Powerful Command-Line Applications in Go* (Ricardo Gerardi): ch. 5, "Improving the
  Performance of Your CLI Tools" (streaming CSV with `csv.Reader.Read` and `ReuseRecord`
  instead of `ReadAll`).
- Package docs: [encoding/json](https://pkg.go.dev/encoding/json) (see `Decoder.Token`,
  `RawMessage`, `DisallowUnknownFields`), [encoding/csv](https://pkg.go.dev/encoding/csv),
  [go.yaml.in/yaml/v3](https://pkg.go.dev/go.yaml.in/yaml/v3),
  [sigs.k8s.io/yaml](https://pkg.go.dev/sigs.k8s.io/yaml).
- [RFC 4180](https://www.rfc-editor.org/rfc/rfc4180) (CSV),
  [RFC 8259](https://www.rfc-editor.org/rfc/rfc8259) (JSON), [YAML 1.2.2](https://yaml.org/spec/1.2.2/).
- Kubernetes docs: [Managing resources](https://kubernetes.io/docs/concepts/cluster-administration/manage-deployment/)
  (multi-document manifests).
