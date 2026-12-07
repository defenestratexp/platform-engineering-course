# Platform SDK: is this API change breaking?

**Budget:** ~60m  ·  **Needs:** Python 3
**Module:** [15 Platform engineering](../../README.md)  ·  **Lesson:** [f06](../../../00-fundamentals/f06-data-formats/)

## The ask

From the platform lead:

> Six teams call the Shipit deploy API, through three different client libraries. Last
> month someone made `strategy` required and called it 1.5.0, and two teams' deploys broke
> on a Friday. I want a CI gate: given the old spec and the new one, list every change,
> say whether it's breaking, and fail the build if the version in the new spec is wrong.

Write it in `solve.py`. This is a small, rule-based version of what `oasdiff` does; the
point is that you can state the rules, not that you reinvent the tool.

## Input

`python3 solve.py <old.json> <new.json>`: two OpenAPI 3.0 documents, as JSON.

What to compare (nothing else changes in the test cases):

- **Operations**: each method (`get put post delete patch`) under each path. Its ID is
  `METHOD path`, e.g. `POST /deployments` or `GET /deployments/{id}`.
- **`$ref`**: only local refs, `#/components/schemas/<Name>`. A ref can point at a schema
  that is itself a ref; resolve until you reach a real schema. Resolve before comparing
  anything. A `$ref` used in five places changes five places.
- **Request side** (what a client sends), for operations in both specs:
  - parameters, keyed by `in` and `name`; location `param.<in>.<name>`. A parameter is
    required if `required` is true, and path parameters always are.
  - top-level properties of the `application/json` request body schema; location
    `request.body.<property>`. Required means listed in that schema's `required` array.
- **Response side** (what a client reads): top-level properties of each `application/json`
  response schema, for **status codes present in both specs**; location
  `response.<code>.<property>`. Responses without JSON content are ignored.
- A field's **type** is its resolved schema's `type`. Its **enum** is the resolved
  schema's `enum`; compare enums only when both sides have one. Its **description** is the
  resolved schema's `description` (for a parameter, the parameter's own `description`).

## The rules

| Class | Code | When |
| --- | --- | --- |
| BREAKING | `operation-removed` | an operation is gone |
| BREAKING | `request-removed` | a request parameter or body property is gone |
| BREAKING | `request-required-added` | a new request field that is required |
| BREAKING | `request-became-required` | an optional request field became required |
| BREAKING | `request-type-changed` | a request field's type changed |
| BREAKING | `request-enum-value-removed` | a request enum lost at least one value |
| BREAKING | `response-property-removed` | a response property is gone |
| BREAKING | `response-type-changed` | a response property's type changed |
| WARNING | `response-enum-value-added` | a response enum gained a value (clients with an exhaustive switch break) |
| NONBREAKING | `operation-added` | a new operation |
| NONBREAKING | `operation-deprecated` | `deprecated` went from absent/false to true |
| NONBREAKING | `request-optional-added` | a new optional request field |
| NONBREAKING | `request-became-optional` | a required request field became optional |
| NONBREAKING | `request-enum-value-added` | a request enum gained a value |
| NONBREAKING | `response-property-added` | a new response property |
| NONBREAKING | `response-enum-value-removed` | a response enum lost a value |
| DOCS | `docs-changed` | `info.description`, an operation's `summary` or `description`, or a field's description changed |

- One line per (code, operation, location). An enum that both gains and loses values is
  two lines. When a type changes, don't also compare that field's enum.
- Operation-level codes use location `-`. `info.description` uses operation `-` and
  location `info`.

**The bump:** any BREAKING → `major`; else any WARNING or NONBREAKING → `minor`; else any
DOCS → `patch`; else `none`.

**The next version**, from the old spec's `info.version` (always plain `X.Y.Z`):

- `X >= 1`: semver. major → `X+1.0.0`, minor → `X.Y+1.0`, patch → `X.Y.Z+1`.
- `X == 0`: this team's policy for 0.y.z (the Cargo convention; semver itself promises
  nothing below 1.0): major → `0.Y+1.0`, minor or patch → `0.Y.Z+1`.
- none → unchanged.

## Output

```
<CLASS> <code> <operation> <location>     one line per change, sorted by byte order
bump <major|minor|patch|none>
next <version>
```

**Exit 0** if the new spec's `info.version` equals `next`; otherwise **exit 1** (say why on
stderr; stderr isn't graded). Nothing else on stdout.

## Worked example

`./setup.sh` writes `work/sample/`: the new spec adds an optional `notes` body property,
adds `blue-green` to the `strategy` enum, rewords one summary, and declares 1.5.0.

```
DOCS docs-changed GET /deployments/{id} -
NONBREAKING request-enum-value-added POST /deployments request.body.strategy
NONBREAKING request-optional-added POST /deployments request.body.notes
bump minor
next 1.5.0
```

Exit 0.

## Grading

```bash
./verify.sh
```

Ten hidden spec pairs; stdout and the exit code must match exactly. Each case's input and
your output are kept in `.verify-last/<case>/`. Don't read `gen.py` before you're done.

## Rules

- **No AI assistance.** Restate the rules out loud before you type.

## Done when

`verify.sh` prints PASS **and** you can say, without the table, why a new response enum
value is a warning and a new required request field is breaking, and what Stripe, Google
(AIP-180) or semver would call each one.

## Cleanup

```bash
./teardown.sh
```
