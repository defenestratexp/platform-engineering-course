# l23 challenge: a consumer-driven contract verifier

**Type:** build to a contract. **Time:** about 2.5 hours. **Needs:** Go 1.25+ (gcc for `-race`).
Standard library only.

Six teams consume the inventory API. Each keeps end-to-end tests against a shared staging
environment, and they fail so often that nobody reads them: last month a field rename
reached production behind a wall of red that everyone had learned to ignore. The platform
team's plan: each consumer writes down, in a contract file, the requests it makes and the
parts of each response it relies on; the provider's CI replays every consumer's contracts
against the provider and fails on a mismatch, before merge. Write the verifier.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...
```

`work/` is a module, `example.com/contract`. `contract.go` holds the contract file's types
and `Load` (provided), and `Verify` (yours). `contracts/` has an example contract from the
`checkout-web` team for the l20 inventory API, and `cmd/verify` runs a contract against a
provider at a URL. Keep the exported names and signatures; add anything else.

## The contract

### The file

A contract is JSON (see the types in `contract.go` and `contracts/` for an example):
a consumer, a provider, and a list of **interactions**. Each interaction has a
`description`, an optional `provider_state`, a `request` (method, path with optional query,
headers, optional JSON body) and a `response`: the `status`, the `headers` the consumer
reads, an optional `body` and optional `matchers`.

### Verify(c, h, states)

Runs every interaction of `c`, in order, against the handler `h`, and returns every
mismatch it finds, across all interactions (an empty or nil slice: the provider honours the
contract). Each mismatch has the interaction's `Description`, a `Path` and a non-empty
`Detail` for humans.

For each interaction:

1. **Provider state.** If `provider_state` is set, call `states[provider_state]`
   immediately before sending the request. No handler, or a handler that returns an error:
   one mismatch at path `state`, and the request is **not** sent.
2. **Request.** Send exactly one request: the method, the path (with its query), each
   header, and the body bytes if there is a body. When there is a body,
   `Content-Type: application/json` is sent unless the contract's headers set it.
3. **Status.** Must equal the expected status. If not: one mismatch at `status`, and
   nothing else is checked for this interaction.
4. **Headers.** For each expected header: the response's value must equal it, except
   `Content-Type`, where only the media type must match (`application/json; charset=utf-8`
   matches `application/json`). Mismatch at `header.<Name as written in the contract>`.
5. **Body**, only if the contract has one. If the response body isn't JSON: one mismatch at
   `body`. Otherwise compare the expected value with the actual one, starting at path
   `body`. Object members are `.name`, array elements `[i]` (the actual index):
   `body.items[1].id`.

**Comparing at a path, without a matcher:**

- The JSON kinds must be the same (null, boolean, number, string, array, object), else a
  mismatch at that path.
- Objects: every member of the expected object must be present (missing: a mismatch at the
  member's path), and is compared in turn. Members the consumer didn't list are ignored.
- Arrays: same length (else one mismatch at the array's path), element by element.
- Scalars: equal (numbers as numbers: `2` equals `2.0`).

**Matchers** are keyed by path, written with `[*]` for "any index": `body.items[*].id`.
A matcher at a path applies instead of the rules above:

- `{"match": "regex", "regex": "..."}`: the actual value must be a string matching the
  regular expression (Go syntax, unanchored unless the pattern anchors it).
- `{"match": "type"}`: the actual value must have the expected value's kind. Below it,
  everything is compared by kind only (any number matches a number, and so on), objects
  still need every expected member, and a more specific matcher deeper down still applies.
- `{"match": "type", "min": n}` on an array: the actual array has at least `n` elements
  (else one mismatch at the array's path), and **every** actual element is compared, by
  kind, with the **first** expected element.

Inside a type-matched array, elements below follow the same rule: any length, each element
compared by kind with the first expected one.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` builds, checks gofmt and go vet, then adds its own tests as an external package
and runs everything with `-race`. The tests run your `Verify` with a fixed contract
(five interactions, two provider states) against a small provider, first as written (no
mismatches, provider states set up right before their interactions, one request per
interaction), then with one breaking change at a time, and compare the set of
(interaction, path) pairs you report. Changes a consumer doesn't care about must pass.

Then try it on a real provider: run your l20 inventory API (a fresh one:
`go run ./cmd/inventory` in l20's `work/`), and from here `go run ./cmd/verify -url
http://127.0.0.1:8080`. And you can explain, without notes, what a contract test catches
that the provider's own tests don't, and what it can't catch.

## Rules

- No AI assistance. The tutorial, `go doc encoding/json`, `go doc net/http/httptest` and
  `go doc regexp` are your references.
- Write your own tests first; the starter has none. Note in `MY-NOTES.md` one bug your tests
  found and one only `verify.sh` found.
- Don't edit `verify.sh` or `starter/`.
