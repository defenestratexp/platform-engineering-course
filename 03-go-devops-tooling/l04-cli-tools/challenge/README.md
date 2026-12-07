# l04 challenge: `fleetctl`, a small kubectl-style CLI

**Type:** build to a contract. **Time:** 90-120 minutes.

The team keeps the desired state of a few services in a JSON file that a reconciler applies.
People edit it by hand, and a broken edit took a service to zero replicas last month. You're
asked for a proper CLI in front of it, in the style everyone already knows from `kubectl`:
verbs and nouns, `-o json`, `--dry-run`, predictable exit codes, and a `drain` that can be
stopped safely with Ctrl-C. Standard library only.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o fleetctl . && ./fleetctl --file fleet.example.json get services
```

`work/` is a module, `example.com/fleetctl`, with a stub `main.go` at its root and an example
fleet file.

## Contract

### The fleet file

```json
{"services": [
  {"name": "api", "replicas": 3, "image": "registry.example.com/api:1.4.2",
   "labels": {"team": "core", "tier": "backend"}}
]}
```

Service names are unique. `labels` may be missing or empty.

### Commands

```
fleetctl get services [-l SELECTOR]
fleetctl get service NAME
fleetctl scale service NAME --replicas N [--dry-run]
fleetctl drain service NAME [--interval DURATION]
```

**Flags may appear anywhere after the program name**: before the verb, between the words, or
at the end (`fleetctl -o json get services`, `fleetctl get -o json services` and
`fleetctl get services -o json` are the same). Both `-x` and `--x` work, as do `--x=v` and
`--x v`. Every flag is accepted by every command; a flag that doesn't apply is ignored.

| Flag | Meaning |
|---|---|
| `--file PATH` | the fleet file |
| `-o FORMAT`, `--output FORMAT` | `table` or `json` |
| `-l SELECTOR`, `--selector SELECTOR` | `key=value[,key=value...]`: services whose labels match **all** pairs |
| `--replicas N` | for `scale`: required, an integer `>= 0` |
| `--dry-run` | for `scale`: print the result, don't write the file |
| `--interval D` | for `drain`: a `time.ParseDuration` string, default `1s` |

### Where settings come from

`file` and `output` are resolved in this order, highest first:

1. the flag (`--file`; `-o`/`--output`), if given on the command line
2. the environment: `FLEETCTL_FILE`, `FLEETCTL_OUTPUT` (ignored when empty)
3. the config file's `"file"` and `"output"` keys
4. defaults: `fleet.json` in the current directory, and `table`

The **config file** is `$FLEETCTL_CONFIG` if that is set; otherwise `fleetctl/config.json`
under the user config directory (`os.UserConfigDir()`: `$XDG_CONFIG_HOME`, or `$HOME/.config`
on Linux). It's a JSON object with only the optional keys `file` and `output`. A missing config
file is fine. A config file that exists but isn't valid JSON or has any other key is a config
error (exit `3`).

### Output

**`get services`**, table: a header line, then one line per service **sorted by name**, columns
separated by whitespace:

```
NAME     REPLICAS  IMAGE
api      3         registry.example.com/api:1.4.2
web      2         nginx:1.27
```

`get services`, json: `{"items": [...]}` with the services sorted by name. Each service is an
object with `name`, `replicas`, `image` and `labels` (an object, `{}` if none).

**`get service NAME`**: table is the header plus one line; json is the single service object.

**`scale`**: sets the service's `replicas` and writes the file. Table output is one line,
`service/NAME scaled to N`, with ` (dry run)` appended for `--dry-run`. JSON output is the
resulting service object (in both cases). With `--dry-run` the file isn't touched. When it
writes, the file is replaced **atomically** (temp file plus rename: no partial file, no temp
files left behind), and everything else in it (other services, images, labels) is kept.

**`drain`**: repeatedly waits `--interval`, then lowers the service's replicas by one, writes
the file (atomically), and prints `service/NAME replicas=N` on stdout, until replicas reach
`0`. A service that is already at `0` exits `0` straight away. `-o` doesn't change drain's
output.

Data goes to stdout; errors, warnings and usage go to stderr. **When the exit code isn't
`0`, stdout is empty**, except for lines `drain` printed before it was interrupted.

### Signals

During `drain`, `SIGINT` or `SIGTERM` stops it **promptly**: the wait in progress is cut short
(don't sleep out the interval), no further step starts, the file holds the last completed step,
and the exit code is `130` for `SIGINT` and `143` for `SIGTERM`.

### Exit codes

| Code | When |
|---|---|
| `0` | success |
| `1` | the named service doesn't exist, or the file couldn't be written |
| `2` | usage: no command, unknown verb or noun, wrong number of arguments, unknown flag, bad `-o` value, bad selector, missing or negative `--replicas`, bad `--interval` |
| `3` | the fleet file is missing, unreadable or not valid JSON; or the config file is invalid |
| `130` / `143` | `drain` interrupted by `SIGINT` / `SIGTERM` |

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes about 20 seconds)
```

`verify.sh` builds `fleetctl` and runs it black-box: every command in table and JSON form,
flags in every position, selectors, each layer of the settings precedence (flags, environment,
`$FLEETCTL_CONFIG`, `$XDG_CONFIG_HOME`, the current directory), `scale` with and without
`--dry-run` (checking how the file was replaced), usage and data errors, and `drain` run to
completion and interrupted with `SIGINT` and `SIGTERM`, timing how quickly it stops.

## Rules

- No AI assistance. `go doc flag.FlagSet`, `go doc flag.FlagSet.Visit`,
  `go doc os/signal.Notify`, `go doc text/tabwriter` and the tutorial are your references.
- Structure the program as `run(args, getenv, stdout, stderr) int` (or similar) and write at
  least one test that calls it. verify runs your tests with `-race`.
- Before running `verify.sh`, run a `drain` with `--interval 5s`, press Ctrl-C, and time how
  long it takes to exit. Write it in `MY-NOTES.md`.
- Don't edit `verify.sh` or `starter/`.
