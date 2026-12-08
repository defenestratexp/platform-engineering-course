# l04 CLI tools: flags, subcommands, config precedence, output, signals, tests

By the end you can build a multi-command CLI with the standard `flag` package, decide when
cobra and viper are worth their weight, resolve settings from flags, environment, a config
file and defaults in the right order, choose exit codes and output streams that scripts can
rely on, offer `-o json` and `--dry-run`, stop cleanly on Ctrl-C or `SIGTERM`, and test the
whole thing without building a binary.

## Why it matters on a platform team

The tools a platform team ships (deploy helpers, cluster checks, release scripts) are used by
other engineers and, more often, by other programs: CI jobs, cron, Kubernetes Jobs. Programs
need stable output formats and exit codes they can branch on. People need `--dry-run`, useful
errors and a tool that doesn't leave things half-done when they press Ctrl-C. A tool that
prints `Error!` to stdout and exits `0` breaks every pipeline that calls it.

## Concepts

### The `flag` package, properly

```go
fs := flag.NewFlagSet("fleetctl", flag.ContinueOnError)
fs.SetOutput(stderr)                               // usage and errors go to stderr
replicas := fs.Int("replicas", -1, "desired replica count")
dryRun := fs.Bool("dry-run", false, "print what would change, change nothing")
var output string
fs.StringVar(&output, "o", "", "output format: table|json")
fs.StringVar(&output, "output", "", "output format: table|json") // a long alias for the same variable
if err := fs.Parse(args); err != nil {
	if errors.Is(err, flag.ErrHelp) {
		return 0 // -h or --help: usage was printed
	}
	return 2
}
```

How it behaves:

- **Use your own `FlagSet`** rather than the global `flag.CommandLine`. With
  `flag.ContinueOnError`, `Parse` returns an error instead of calling `os.Exit(2)` itself,
  which is what makes the tool testable.
- `-name value`, `-name=value`, `--name value` and `--name=value` are all accepted: the
  package treats one and two dashes the same.
- **Boolean flags take no separate value.** `--dry-run false` sets `dry-run` to `true` and
  leaves `false` as a positional argument. Write `--dry-run=false`.
- `-h` and `-help` print usage (`fs.Usage`, which you can replace) and return
  `flag.ErrHelp`.
- **Parsing stops at the first non-flag argument.** In `get services -o json`, `Parse` sees
  `get`, stops, and `-o json` stays in `fs.Args()` unparsed. More on this below.
- `fs.Visit(func(f *flag.Flag){...})` walks only the flags that were **set on the command
  line**. That is how you tell "the user passed `-o table`" from "`-o` has its default
  value", which config precedence needs.
- Types the package lacks: implement `flag.Value` (`String() string` and `Set(string) error`)
  and register it with `fs.Var`. `Set` runs during `Parse`, so bad input is rejected there,
  with the flag name in the error:

  ```go
  type selector map[string]string // -l team=core,tier=web

  func (s selector) String() string { return fmt.Sprint(map[string]string(s)) }
  func (s selector) Set(v string) error {
  	for _, kv := range strings.Split(v, ",") {
  		k, val, ok := strings.Cut(kv, "=")
  		if !ok || k == "" {
  			return fmt.Errorf("want key=value, got %q", kv)
  		}
  		s[k] = val
  	}
  	return nil
  }
  // sel := selector{}; fs.Var(sel, "l", "label selector")
  ```

### Subcommands and flags anywhere

Users of `kubectl`, `helm` and `gcloud` expect `tool get services -o json` and
`tool -o json get services` to mean the same thing. The standard `flag` package stops at the
first positional, so you resume parsing yourself:

```go
// parseAll parses flags that appear anywhere in args and returns the positionals in order.
func parseAll(fs *flag.FlagSet, args []string) ([]string, error) {
	var pos []string
	for {
		if err := fs.Parse(args); err != nil {
			return nil, err
		}
		args = fs.Args()
		if len(args) == 0 {
			return pos, nil
		}
		if args[0] == "--" { // conventional "end of flags": the rest are positionals
			return append(pos, args[1:]...), nil
		}
		pos = append(pos, args[0])
		args = args[1:]
	}
}
```

Then dispatch on the positionals: `switch pos[0] { case "get": ...; case "scale": ... }`,
with a usage error (exit `2`) for an unknown verb or the wrong number of arguments.

The alternative layout gives each subcommand its own `FlagSet`, so `scale` has `--replicas`
and `get` does not. That is cleaner when commands have many distinct flags; one shared set is
simpler when most flags are global.

### cobra, pflag and viper: when they earn their place

**cobra** (built on **pflag**) is what `kubectl`, `helm`, `gh` and many others use. It gives
you nested commands, flags interspersed with arguments, `-o`/`--output` short forms,
per-command help, "did you mean" suggestions, shell completion and generated docs. **viper**
layers config files, environment variables and flags.

| Use the standard library when | Reach for cobra (and maybe viper) when |
|---|---|
| a handful of flags, one or two verbs | many nested commands that other teams will use daily |
| the tool runs mostly in CI or cron | shell completion and polished help matter |
| you want zero dependencies to audit and update | the team already standardises on it |

Trade-offs worth knowing: cobra calls `os.Exit` in some helpers, so prefer `RunE` (return an
error) to `Run`, set `SilenceUsage: true` so a runtime error doesn't dump the whole usage
text, and pass a context in with `ExecuteContext(ctx)` and `cmd.Context()`. viper is large,
lower-cases every key, and its precedence rules are easy to get subtly wrong; many teams use
cobra with a small hand-written config loader instead.

### Config precedence

The near-universal order, highest first:

1. **flags** on the command line
2. **environment variables** (`TOOL_OUTPUT=json`)
3. **config file** (`~/.config/tool/config.json`)
4. **built-in defaults**

Implement it as one function that starts at the bottom and lets each layer overwrite only
what it actually sets:

```go
type settings struct {
	File   string
	Output string
}

func resolve(fileCfg settings, env func(string) string, flagSet map[string]string) settings {
	s := settings{File: "fleet.json", Output: "table"} // 4. defaults
	if fileCfg.File != "" {                              // 3. config file
		s.File = fileCfg.File
	}
	if fileCfg.Output != "" {
		s.Output = fileCfg.Output
	}
	if v := env("FLEETCTL_FILE"); v != "" { // 2. environment
		s.File = v
	}
	if v := env("FLEETCTL_OUTPUT"); v != "" {
		s.Output = v
	}
	if v, ok := flagSet["file"]; ok { // 1. flags that were actually given
		s.File = v
	}
	if v, ok := flagSet["output"]; ok {
		s.Output = v
	}
	return s
}
```

`flagSet` comes from `fs.Visit`. Taking `env` as a function (`os.Getenv` in production, a map
lookup in tests) keeps the function pure and easy to test. `os.UserConfigDir()` returns
`$XDG_CONFIG_HOME` (or `~/.config`) on Linux and the right place on macOS and Windows.

### Exit codes and output streams

- `0` success; `1` the operation failed (not found, conflict, remote error); `2` **usage**
  (bad flags, wrong arguments), the convention `flag` and most Unix tools follow. Use further
  codes only when callers need to tell cases apart, and document them.
- `128 + n` when stopped by signal `n`: `130` for `SIGINT` (2), `143` for `SIGTERM` (15).
  Shells and CI systems recognise these.
- **stdout is for data**, the thing a caller pipes into `jq` or saves to a file.
  **stderr is for people**: progress, warnings, errors and usage. On failure, stdout should
  usually be empty, so a caller never parses an error message as data.
- **Machine-readable output**: offer `-o json` with a stable shape (`{"items": [...]}` for
  lists, the object itself for one item), and keep the human table for the default.
  `text/tabwriter` aligns columns:

  ```go
  tw := tabwriter.NewWriter(stdout, 0, 8, 2, ' ', 0)
  fmt.Fprintln(tw, "NAME\tREPLICAS\tIMAGE")
  for _, s := range svcs {
  	fmt.Fprintf(tw, "%s\t%d\t%s\n", s.Name, s.Replicas, s.Image)
  }
  tw.Flush()
  ```

- **`--dry-run`** runs everything up to the change itself (load, validate, compute the
  result, print it) and then doesn't write. Make it obvious in the output that nothing
  happened.

### Signals and clean shutdown

`signal.NotifyContext` (Go 1.16) turns signals into context cancellation:

```go
ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
defer stop()
```

Pass `ctx` to every slow operation: HTTP requests, waits (`select` on `ctx.Done()` and a
timer), loops (`if ctx.Err() != nil { ... }`). When the signal arrives the context is
cancelled, the work returns early, deferred cleanup runs, and `main` picks the exit code.

Details that matter:

- Kubernetes sends `SIGTERM` to a pod's processes, waits `terminationGracePeriodSeconds`
  (30 s by default), then sends `SIGKILL`, which can't be caught. Finish or roll back in that
  window.
- Decide what "stop" means for a multi-step operation: finish the current step and leave a
  consistent state, never stop halfway through a write. Atomic writes (l01) make that easy.
- After the first signal, call `stop()`: the default behaviour returns, so a second Ctrl-C
  kills the process immediately. Users expect that.
- To know **which** signal arrived (for `130` versus `143`), use `signal.Notify` with a
  buffered channel (`make(chan os.Signal, 1)`) and cancel the context yourself.
- Test against a built binary. A signal sent to `go run` goes to the `go` command, not your
  program.

### Testing a CLI

Make `main` a thin wrapper around a function whose inputs and outputs are all parameters:

```go
func main() {
	os.Exit(run(os.Args[1:], os.Getenv, os.Stdout, os.Stderr))
}

func run(args []string, getenv func(string) string, stdout, stderr io.Writer) int {
	// everything else
}
```

Tests then call `run` directly, many times, in parallel, with no process start-up:

```go
func TestGetJSON(t *testing.T) {
	var out, errb bytes.Buffer
	env := map[string]string{"FLEETCTL_FILE": writeFixture(t)}
	code := run([]string{"get", "services", "-o", "json"}, func(k string) string { return env[k] }, &out, &errb)
	if code != 0 {
		t.Fatalf("exit %d: %s", code, errb.String())
	}
	// decode out.Bytes() and compare
}
```

Nothing in `run` may call `os.Exit`, `log.Fatal`, or read `os.Args` or the real environment;
those are what make a CLI untestable. Signal handling is the one part best tested end to end:
build the binary in the test (`go build` into `t.TempDir()`), start it with `exec.Command`,
and send the signal with `cmd.Process.Signal`.

## Try it

Flags after positionals, with and without resuming the parse:

```bash
mkdir -p /tmp/clitry && cd /tmp/clitry && go mod init example.com/clitry
cat > main.go <<'EOF'
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	fs := flag.NewFlagSet("demo", flag.ContinueOnError)
	out := fs.String("o", "table", "output")
	resume := os.Getenv("RESUME") == "1"
	args := os.Args[1:]
	var pos []string
	for {
		if err := fs.Parse(args); err != nil {
			os.Exit(2)
		}
		args = fs.Args()
		if !resume || len(args) == 0 {
			pos = append(pos, args...)
			break
		}
		pos, args = append(pos, args[0]), args[1:]
	}
	fmt.Printf("positionals=%q o=%q\n", pos, *out)

	if len(pos) > 0 && pos[0] == "wait" {
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		select {
		case <-ctx.Done():
			fmt.Fprintln(os.Stderr, "interrupted:", ctx.Err())
			os.Exit(130)
		case <-time.After(30 * time.Second):
		}
	}
}
EOF
go build -o demo .
./demo get services -o json
RESUME=1 ./demo get services -o json
./demo -o json get services
```

Expect the first run to print `positionals=["get" "services" "-o" "json"] o="table"`: the
flag was never parsed. With `RESUME=1` you get `positionals=["get" "services"] o="json"`, the
same as the third run.

Then:

1. `./demo wait`, press Ctrl-C, and run `echo $?`. You should see `interrupted: context
   canceled` and `130`.
2. `./demo wait & sleep 1; kill -TERM %1; wait %1; echo $?` shows the same for `SIGTERM`.
   (The demo exits `130` for both; the challenge asks you to tell them apart.)
3. `go run . wait` and Ctrl-C: notice the exit status the shell reports comes from `go run`,
   not your program.

`rm -rf /tmp/clitry` when done.

## Common mistakes

- **Flags after positionals silently ignored** (`tool get services -o json` prints a table).
- **`--dry-run false`** enabling dry run.
- **Errors on stdout**, or a partial table printed before the error: callers parse garbage.
- **`os.Exit` deep inside the program**: deferred cleanup (temp files, terminal state) is
  skipped and the code can't be tested.
- **Precedence by default value** ("if output == "table" then use env"): a user who
  explicitly passes `-o table` gets overridden by the environment. Use `fs.Visit`.
- **`time.Sleep` in a loop that should be cancellable**: Ctrl-C waits for the sleep.
- **Unbuffered signal channel**: `signal.Notify` doesn't block to deliver, so a signal can be
  missed.
- **Secrets in flags**: they appear in `ps` output and shell history. Use the environment or
  a file.

## Check yourself

1. Why does `tool get services -o json` ignore `-o` with the standard `flag` package, and how
   do you fix it without cobra?
2. `FLEETCTL_OUTPUT=json` is set and the user runs `tool -o table get services`. Which output
   wins, and how does your code know the flag was given?
3. Which exit code should a tool return for an unknown flag? For "service not found"? After
   Ctrl-C?
4. A tool prints a progress bar and then the result as JSON. Where should each go?
5. Your drain command is between steps when `SIGTERM` arrives. What should it do, and what
   makes "leave the file consistent" easy?
6. What does `run(args, getenv, stdout, stderr) int` buy you over writing everything in
   `main`?

<details>
<summary>Answers</summary>

1. `flag.Parse` stops at the first non-flag argument (`get`), leaving `-o json` as a
   positional. Resume parsing after each positional (a loop over `fs.Parse(fs.Args()[1:])`),
   collecting positionals as you go.
2. The flag wins. `fs.Visit` reports only flags set on the command line, so the code knows
   `-o` was given explicitly even though `table` is also the default.
3. `2` for usage errors such as an unknown flag; `1` for an operational failure such as not
   found; `130` (128 + 2) after `SIGINT`.
4. The progress bar to stderr, the JSON to stdout, so `tool ... | jq` still works.
5. Stop waiting immediately, don't start another step, leave the last completed step's state
   on disk, and exit with `143`. Writing each step atomically (temp file + rename) means the
   file is always one complete version, whenever the signal lands.
6. The whole CLI becomes a function you can call from tests with fake args, environment and
   buffers, quickly and in parallel, with no `os.Exit` ending the test process.

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 7, "Writing Command-Line Tooling".
- *Powerful Command-Line Applications in Go* (Ricardo Gerardi): ch. 1, "Your First Command-Line
  Program in Go", and ch. 2, "Interacting with Your Users" (flags, environment, stdin, exit
  codes, testing a CLI), and ch. 7, "Using the Cobra CLI Framework".
- Package docs: [flag](https://pkg.go.dev/flag) (`FlagSet`, `Value`, `Visit`),
  [os/signal](https://pkg.go.dev/os/signal) (`NotifyContext`),
  [text/tabwriter](https://pkg.go.dev/text/tabwriter), [os](https://pkg.go.dev/os)
  (`UserConfigDir`).
- [cobra](https://pkg.go.dev/github.com/spf13/cobra) and the
  [cobra user guide](https://github.com/spf13/cobra/blob/main/site/content/user_guide.md);
  [viper](https://pkg.go.dev/github.com/spf13/viper).
- [Command Line Interface Guidelines](https://clig.dev/) (a community guide to CLI design).
- Kubernetes docs: [Pod termination](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/#pod-termination).
