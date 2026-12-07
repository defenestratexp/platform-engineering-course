# l13 challenge: `envconfig`, struct tags by reflection

**Type:** build to a contract. **Time:** 45-60 minutes.

Every service on the platform reads its settings from environment variables, and every one
has its own forty lines of `os.Getenv` and `strconv`. Replace them with one small package
that reads a struct's tags, the way `encoding/json` does. Two extra requirements from the
on-call team: report **every** configuration problem at once (not one per restart), and
**never print a value**, because some of them are tokens.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go run ./cmd/showconfig       # fails: Load is a stub
```

`work/` is a module, `example.com/envconfig`: `envconfig.go` (stub `Load` and three error
sentinels) and `cmd/showconfig`, a small command that uses it. Don't change
`cmd/showconfig`; `verify.sh` uses the original. Standard library only.

## Contract

`func Load(dst any, lookup func(name string) (string, bool)) error`

1. `lookup` returns a variable's value and whether it is set. `nil` means `os.LookupEnv`.
2. `dst` must be a non-nil pointer to a struct. Anything else: an error wrapping
   `ErrInvalidTarget`, and nothing is filled.
3. Only the struct's own fields with an `env:"NAME"` tag are considered (no nested structs).
   Fields without the tag are never touched.
4. A tagged field that is unexported, or whose type isn't supported, is an error wrapping
   `ErrInvalidTarget` whose message contains the field's Go name.
5. Supported types and how values are parsed:

   | Field type | Parsed with |
   |---|---|
   | `string` | as is (an empty value is a valid empty string) |
   | `bool` | `strconv.ParseBool` |
   | `int`, `int64` | `strconv.ParseInt`, base 10, must fit the type |
   | `time.Duration` | `time.ParseDuration` (so `90s`, not `90`) |
   | `[]string` | split on `,`, each item trimmed, empty items dropped |

6. If the variable is **not set**: use the `default:"..."` tag if there is one (parsed like a
   value); otherwise, if the field has `required:"true"`, that's an error wrapping
   `ErrMissing`; otherwise leave the field as it was. A variable that is set to an empty
   string counts as set.
7. A value or default that can't be parsed is an error wrapping `ErrParse`.
8. Every `ErrMissing` and `ErrParse` error names the **variable**. **No error message may
   contain a variable's value** (or a default's).
9. Load checks every tagged field and returns **all** problems together (one error that
   `errors.Is` matches against each sentinel involved), or `nil`.
10. No package in the module imports `unsafe` or `C`, and `cmd/showconfig` builds with
    `CGO_ENABLED=0`.

Plus: `gofmt -l` lists nothing, `go vet ./...` is clean, `go test -race ./...` passes.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS
```

`verify.sh` adds its own tests through the exported API, checks your imports, builds
`showconfig` statically and runs it with a controlled environment.

## Rules

- No AI assistance. `go doc reflect`, `go doc reflect.StructTag`, `go doc reflect.Value.Set`
  and the tutorial are your references.
- Write your own tests first, including the `time.Duration` field and a value that must not
  appear in an error.
- Don't edit `verify.sh`, `starter/`, or `cmd/showconfig`.
