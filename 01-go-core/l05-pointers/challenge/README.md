# l05 challenge: a PATCH that knows what you didn't send

**Type:** build to a contract. **Time:** 45-90 minutes.

The deployment service has a PATCH endpoint. Its current `Patch` type uses plain values, so
`{}` and `{"replicas": 0}` decode to the same thing, and every patch that doesn't mention
replicas scales the deployment to zero. You're rebuilding the `patch` package so that
"absent", "null" and "zero" are three different things.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go test ./...     # fails: the functions are stubs
```

## Contract

**Types.** `Deployment` stays exactly as it is. `Patch` must have these exported fields, with
these types and JSON names:

| Field | Type | JSON |
|---|---|---|
| `Image` | `*string` | `image` |
| `Replicas` | `*int` | `replicas` |
| `Paused` | `*bool` | `paused` |
| `Labels` | `map[string]*string` | `labels` |

A nil pointer (or a nil `Labels` map) means "leave this unchanged".

**`func Ptr[T any](v T) *T`** returns a pointer to a new copy of `v`, so callers can write
`Patch{Replicas: patch.Ptr(0)}`. (It's one line; generics are covered properly in l07.)

**`func Decode(data []byte) (Patch, error)`** parses a JSON body.

- A field that is absent **or** `null` leaves the corresponding `Patch` field nil.
- `0`, `false` and `""` are real values and must be kept.
- In `labels`, a key with a string value sets that label (even to `""`); a key with `null`
  deletes it.
- Errors (return the zero `Patch` and a non-nil error): invalid JSON or anything that isn't a
  single JSON object; **unknown fields**; wrong types; `replicas` < 0; `image` present but
  `""`; an empty label key; anything after the object other than whitespace.

**`func Apply(d Deployment, p Patch) Deployment`** returns `d` with every non-nil field of `p`
applied. It never modifies `d` or `p`, including their maps: the returned `Labels` map must
not be shared with `d.Labels`, so a caller can edit the result safely. It works when
`d.Labels` is nil.

**`func ApplyAll(ds []Deployment, p Patch)`** applies `p` to every element of `ds`, so that
the caller sees the change in its own slice.

**`func Scale(d *Deployment, delta int) error`** adds `delta` to `d.Replicas`, in the caller's
deployment. It returns an error, and changes nothing, if `d` is nil or the result would be
negative.

**Also:** `gofmt -l` lists nothing, `go vet ./...` is clean, standard library only.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` copies `work/` to a temporary directory, restores the original `patch_test.go`,
adds **its own test cases** against the exported API, and runs gofmt, vet and
`go test -race`. To start over, delete `work/` and rerun `./setup.sh`.

## Rules

- No AI assistance. `go doc encoding/json`, `go doc encoding/json.Decoder`, the spec, and the
  lesson are your references.
- Write your own table-driven tests first, one row per contract bullet. Note in `MY-NOTES.md`
  which cases you thought of and which `verify.sh` found.
- Don't edit `verify.sh`, `starter/`, or `patch_test.go`.
