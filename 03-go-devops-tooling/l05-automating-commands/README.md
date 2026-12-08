# l05 Automating commands: `os/exec`, SSH, and rollouts that stop in time

By the end you can run other programs from Go without a shell in the way, capture their
output and exit codes, give each one a timeout that really ends it (and everything it
started), run remote commands over SSH with host keys checked, fan work out over many hosts
with a concurrency limit, and structure a rollout as canaries first, then waves that stop
when a failure budget is spent.

## Why it matters on a platform team

A lot of platform tooling is glue: a Go program that calls `kubectl`, `helm`, `terraform` or
`gcloud`, or runs a command on a fleet of machines. Glue is where outages start. A tool that
builds a shell string from a host name can be made to run anything. A tool without timeouts
hangs a CI job for an hour. A tool that changes all 400 hosts at once, with no canary and no
stop condition, turns one bad config into a full outage. This lesson is about writing glue
that fails small.

## Concepts

### `exec.Command` is not a shell

```go
cmd := exec.Command("kubectl", "rollout", "status", "deploy/"+name, "-n", ns)
```

`exec.Command` takes the program and its arguments as a **list**. Go starts the program
directly with that list as its `argv`. No shell is involved, so there is no word splitting,
no globbing (`*`), no `$(...)`, no `;`. A value like `web-1; rm -rf /` arrives as one
argument containing a semicolon, which is exactly what you want.

The dangerous version is the one people write when they're in a hurry:

```go
// DON'T: the host name is now shell code.
exec.Command("sh", "-c", "ssh "+host+" uptime")
```

If you genuinely need shell features (a pipeline, a redirect), keep the shell script fixed
and pass the data as **positional parameters**, which the shell never parses as code:

```go
exec.Command("sh", "-c", `grep -c ERROR "$1" | tee /tmp/count`, "sh", logPath)
//                                                                ^$0   ^$1
```

The name is resolved like a shell would: a bare name (`kubectl`) is looked up in `$PATH`, a
name containing a slash is used as a path. `exec.LookPath` does that lookup on its own. Use
it as a **preflight check** before a multi-step change, so you fail before step one rather
than halfway through because `helm` isn't installed:

```go
for _, tool := range []string{"kubectl", "helm"} {
	if _, err := exec.LookPath(tool); err != nil {
		return fmt.Errorf("preflight: %w", err) // errors.Is(err, exec.ErrNotFound)
	}
}
```

Since Go 1.19, `LookPath` refuses to return a program found through a relative `$PATH`
entry such as `.` (the error is `exec.ErrDot`), so a binary planted in the current
directory can't shadow the real one.

The child inherits your environment and working directory unless you set `cmd.Env` and
`cmd.Dir`. If you set `cmd.Env`, it **replaces** the environment; start from `os.Environ()`
and append when you only want to add a variable.

### Running it and capturing output

| Method | Use it when |
|---|---|
| `cmd.Run()` | only success or failure matters |
| `cmd.Output()` | you want stdout (JSON to parse); stderr is kept in the `*exec.ExitError` on failure |
| `cmd.CombinedOutput()` | you want what a human would have seen, both streams interleaved |
| `cmd.Start()` then `cmd.Wait()` | you stream output while it runs, or feed stdin |

To keep the two streams apart, assign your own writers:

```go
var stdout, stderr bytes.Buffer
cmd.Stdout, cmd.Stderr = &stdout, &stderr
err := cmd.Run()
```

When `cmd.Stdout` is not an `*os.File`, Go creates a pipe and a goroutine that copies from
the pipe into your writer. `Wait` (and so `Run`) does not return until that copy hits
end-of-file. Remember that; it matters for timeouts.

Prefer machine output: `kubectl -o json`, `gcloud --format=json`, `terraform show -json`.
Regex over human-formatted tables breaks the day a column is added.

### Exit codes

`Run` returns `nil` only for exit status 0. A non-zero exit comes back as `*exec.ExitError`:

```go
err := cmd.Run()
var ee *exec.ExitError
switch {
case err == nil:
	// exit 0
case errors.As(err, &ee):
	code := ee.ExitCode() // -1 if it was killed by a signal rather than exiting
	_ = code
default:
	// it never ran: not found, permission denied, bad working directory...
}
```

Those are three different situations and a good tool reports them differently: "the check
said no" (exit 1), "the check was killed" (signal), and "the check couldn't run at all".

### Timeouts: `CommandContext`, `Cancel` and `WaitDelay`

A context (from `context.WithTimeout`) carries a deadline. `exec.CommandContext(ctx, ...)`
watches it: when the deadline passes, Go calls `cmd.Cancel`, which by default sends
**SIGKILL to the direct child**. Contexts are covered properly in module 02; for now, a
context is "a deadline you can pass down", and `defer cancel()` releases its timer.

```go
ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
defer cancel()
cmd := exec.CommandContext(ctx, "terraform", "plan", "-input=false")
```

Two details make this less complete than it looks:

1. **Grandchildren survive.** Killing a shell doesn't kill the `sleep`, `ssh` or daemon it
   started. Worse, the grandchild inherited the stdout pipe, so the copy goroutine never
   sees end-of-file and **`Wait` blocks until the grandchild exits**. Your timeout fired;
   your program still hangs.
2. **SIGKILL gives no chance to clean up.** Sometimes you'd rather send SIGTERM and wait a
   moment.

Since Go 1.20 there are two fields for this:

- `cmd.Cancel func() error`: what to do when the context ends. Replace it to send a
  different signal or to signal a whole process group.
- `cmd.WaitDelay time.Duration`: after the context ends (or the process exits), how long
  `Wait` waits for the I/O copying to finish before it closes the pipes itself and
  returns. It also force-kills the process if it is still alive after the delay. It
  unblocks *your* program, but it does not kill the grandchild.

### Process groups: ending everything a command started

On Linux and macOS every process belongs to a **process group**. Ask for the child to lead
a new group, and you can signal the child and all its descendants at once by sending the
signal to the negative group ID:

```go
cmd := exec.CommandContext(ctx, name, args...)
cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true} // child gets its own group, pgid == pid
cmd.Cancel = func() error {
	return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) // the minus sign means "the group"
}
cmd.WaitDelay = 2 * time.Second // and never let a stuck pipe hold Wait forever
```

A side effect worth knowing: a child in its own group no longer receives the Ctrl-C your
terminal sends to the foreground group. If you want Ctrl-C to stop the whole run, catch the
signal in your program (`signal.NotifyContext`) and cancel the context yourself.

A process can still escape by starting its own new group or session (daemons do this on
purpose). For hard guarantees, Linux has cgroups (`systemd-run --scope`) and Windows has job
objects. For a rollout tool, a process group is the usual answer. `syscall.SysProcAttr`
differs by OS, so code like the above needs a `//go:build unix` file if you also build for
Windows.

### Fan-out with a limit: `errgroup` and `SetLimit`

Running one command per host one after another is slow; starting all of them at once is a
denial-of-service on your own fleet (and your laptop). You want "at most N at a time".

A **goroutine** is a function running concurrently with the rest of the program; `go f()`
starts one. Module 02 covers goroutines, channels and their traps properly. Here you only
need `golang.org/x/sync/errgroup`, which starts goroutines for you, waits for them all,
and can cap how many run at once:

```go
results := make([]Result, len(hosts))
var g errgroup.Group
g.SetLimit(10) // g.Go blocks while 10 are already running
for i, h := range hosts {
	g.Go(func() error {
		results[i] = runOn(ctx, h) // each goroutine writes only its own element: no lock needed
		return nil
	})
}
g.Wait()
```

Notes:

- Since Go 1.22, `i` and `h` are fresh variables in each loop iteration, so the closure
  captures the right host. In older code you'll see `h := h` to force that.
- Because `g.Go` blocks when the limit is reached, the loop starts hosts **in order**,
  and you can stop starting new ones by `break`ing out of it.
- Goroutines that write the same variable need coordination: a `sync.Mutex`, or
  `sync/atomic` types such as `atomic.Int64` for a counter. Writing *different* elements of
  a slice is fine. Run your tests with `go test -race` and the race detector will tell you
  when you got this wrong.
- `errgroup.WithContext` gives you a context that is cancelled when the first goroutine
  returns an error. That is "stop at the first failure", which is often not the policy you
  want for a rollout (you usually want a failure *budget*), so think before using it.
- `golang.org/x/sync/semaphore` (a weighted semaphore) and a buffered channel used as a
  semaphore are the other common ways to cap concurrency. Module 02 builds both.

### SSH from Go: `golang.org/x/crypto/ssh`

Shelling out to `ssh` works (pass `-o BatchMode=yes` so it never waits for a password
prompt), but the library gives you real errors, no dependency on the local client, and
one connection reused for many commands.

```go
import (
	"golang.org/x/crypto/ssh"
	"golang.org/x/crypto/ssh/knownhosts"
)

func dial(addr, user, keyPath, knownHostsPath string) (*ssh.Client, error) {
	key, err := os.ReadFile(keyPath)
	if err != nil {
		return nil, err
	}
	signer, err := ssh.ParsePrivateKey(key)
	if err != nil {
		return nil, err
	}
	hostKeys, err := knownhosts.New(knownHostsPath) // checks the server's key against the file
	if err != nil {
		return nil, err
	}
	cfg := &ssh.ClientConfig{
		User:            user,
		Auth:            []ssh.AuthMethod{ssh.PublicKeys(signer)},
		HostKeyCallback: hostKeys,
		Timeout:         5 * time.Second, // TCP connect + handshake
	}
	return ssh.Dial("tcp", addr, cfg) // addr is "host:22"
}

func runRemote(c *ssh.Client, command string) (string, error) {
	s, err := c.NewSession() // one session per command
	if err != nil {
		return "", err
	}
	defer s.Close()
	var out, errb bytes.Buffer
	s.Stdout, s.Stderr = &out, &errb
	if err := s.Run(command); err != nil {
		var ee *ssh.ExitError // ee.ExitStatus() is the remote exit code
		if errors.As(err, &ee) {
			return out.String(), fmt.Errorf("exit %d: %s", ee.ExitStatus(), errb.String())
		}
		return out.String(), err
	}
	return out.String(), nil
}
```

Things that matter:

- **Host key checking is the security.** The `HostKeyCallback` decides whether this
  server is the one you meant. `ssh.InsecureIgnoreHostKey()` accepts any key, which means a
  mistyped name, a reused IP or an attacker in the path gets your session and whatever you
  send. It is acceptable in a throwaway lab and nowhere else. Use `knownhosts.New` with a
  managed known_hosts file, or `ssh.FixedHostKey` when you have exactly one key, or SSH
  certificates (`ssh.CertChecker`) at scale.
- **A remote command is a string run by the remote user's shell.** Everything about shell
  injection applies again on the far side. Quote carefully or, better, run fixed commands
  that take no data from your input.
- **Credentials**: load keys from files with tight permissions or from an SSH agent
  (`golang.org/x/crypto/ssh/agent`). Never take a password as a flag (it shows up in `ps`
  and shell history); if you must prompt, `golang.org/x/term.ReadPassword` reads without
  echo.
- `ClientConfig.Timeout` covers connecting. A command that hangs needs its own deadline:
  close the session (`s.Close()`) or the client when your context ends.
- On managed Kubernetes you rarely SSH to nodes. The same ideas show up as
  `kubectl exec`, OS Login and IAP on GCP, and SSM Session Manager on AWS.

### The anatomy of a safe change

A useful way to plan any change that touches many targets is to list six things:

1. **Global precondition**: is the system healthy enough to change at all? (No open
   incident, error budget not exhausted, no change freeze.)
2. **Local precondition**: is *this* target ready? (Not already draining, disk not full.)
3. **Action**: the change itself.
4. **Action validation**: did the action do what it said?
5. **Local postcondition**: is the target healthy afterwards? (Serving, passing health
   checks.)
6. **Global postcondition**: is the whole system still healthy?

The rollout around those steps:

- **Canaries**: change one or two targets first, **one at a time**. Optionally *soak*: wait
  a while and watch metrics before going on. If a canary fails, stop. Nothing else is
  touched.
- **Waves**: change the rest with a **concurrency limit**, so at most N targets are
  mid-change at any moment.
- **Failure budget**: count failures as they happen. Once the count exceeds the budget,
  **start nothing new**. Targets already in flight finish (or time out). With concurrency N,
  up to N-1 more failures can arrive after the budget is spent, so the real worst case is
  budget + N - 1 failures. Choose N with that in mind.
- **Soak waits must be cancellable.** `time.Sleep(10 * time.Minute)` can't be interrupted.
  Wait with `select` on a timer and `ctx.Done()` so an operator can abort.

Argo Rollouts canary steps, Kubernetes `maxUnavailable`, GKE surge upgrades and
region-by-region deploys are all this same shape.

## Try it

A command that starts a background child, run with a 1-second timeout:

```bash
mkdir -p /tmp/exectry && cd /tmp/exectry && go mod init example.com/exectry
cat > main.go <<'EOF'
package main

import (
	"bytes"
	"context"
	"fmt"
	"os/exec"
	"time"
)

func main() {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "sh", "-c", "sleep 30 & echo started; wait")
	var out bytes.Buffer
	cmd.Stdout = &out
	start := time.Now()
	err := cmd.Run()
	fmt.Printf("err=%v after %v, output=%q\n", err, time.Since(start).Round(100*time.Millisecond), out.String())
}
EOF
go run .
```

Expect `err=signal: killed after 30s`: the context killed `sh` after one second, but the
background `sleep 30` still held the stdout pipe, so `Run` waited for it. Then:

1. Add `cmd.WaitDelay = 500 * time.Millisecond` and run again. It returns after about 1.5 s.
   Now run `pgrep -af 'sleep 30'` straight away: the orphaned `sleep` is still there.
2. Add `"syscall"` to the imports, plus `cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}`
   and a `cmd.Cancel` that kills `-cmd.Process.Pid`. Run again, and check `pgrep` again:
   nothing left.
3. Change the script to `exit 3` and print the exit code with `errors.As` and
   `ExitCode()`. Then try `cmd := exec.CommandContext(ctx, "no-such-tool")` and compare the
   error type.
4. Run `exec.Command("sh", "-c", "echo hello "+name)` with
   `name := "world; touch /tmp/exectry/pwned"` and look for the file. Then fix it with a
   positional parameter.

`rm -rf /tmp/exectry` when done.

## Common mistakes

- **Building a shell string from data** (`sh -c "... "+host`): command injection.
- **`exec.Command` without a context** in anything automated: one stuck child hangs the
  job forever.
- **Trusting `CommandContext` alone**: the direct child dies, a grandchild keeps the pipe
  open, and `Wait` still blocks. Symptom: the timeout "doesn't work" only for some commands
  (the ones that start helpers or run through a shell).
- **Killing only the direct child**: the run finishes, but stray processes pile up on the
  machine running your tool.
- **Treating every error as "the command failed"**: "exited 1", "was killed" and "could not
  start" need different handling.
- **`ssh.InsecureIgnoreHostKey()` outside a lab**, or `StrictHostKeyChecking=no` on the CLI.
- **Passwords in flags or arguments**: visible in `ps` and in shell history.
- **No canary and no budget**: the first failure is the whole fleet.
- **`time.Sleep` for soak time**: the operator can't stop it.
- **Data races on shared counters**: `go test -race` prints `WARNING: DATA RACE` with both
  stacks. Use `atomic.Int64` or a mutex.

## Check yourself

1. Why is `exec.Command("ping", "-c", "1", host)` safe when `host` is user input, while
   `exec.Command("sh", "-c", "ping -c 1 "+host)` is not?
2. Your tool runs a command with a 10 s `CommandContext`, but sometimes takes 10 minutes to
   return. What is the likely cause, and what two changes fix it?
3. What does `ExitCode()` return for a process killed by SIGKILL, and why does the
   distinction matter in a report?
4. What does a `HostKeyCallback` protect you from, and what should production code use?
5. A rollout has concurrency 5 and a failure budget of 2. What is the most hosts that can
   fail before it stops, and why?
6. Why does an `errgroup.Group` with `SetLimit` start hosts in order, and how do you stop it
   from starting more?

<details>
<summary>Answers</summary>

1. Without a shell, the host is one `argv` element; nothing interprets `;`, `$( )` or
   spaces in it. With `sh -c`, the string is parsed as shell code, so a "host" can contain
   a second command.
2. A grandchild process (from a shell or a helper) inherited the stdout/stderr pipe and is
   still running, so `Wait` waits for the pipe to close. Put the child in its own process
   group and kill the group in `cmd.Cancel`; set `cmd.WaitDelay` so a stuck pipe can never
   hold `Wait` forever.
3. `-1`. A signal death means the command never finished its own logic (a timeout or an
   OOM kill), which is a different problem from "it ran and said no".
4. Talking to the wrong machine: a typo, a recycled IP, or a man-in-the-middle that would
   receive your session and commands. Use `knownhosts.New` with a managed file,
   `ssh.FixedHostKey`, or SSH certificates; never `InsecureIgnoreHostKey`.
5. 2 + 5 - 1 = 6 in the worst case. When the third failure arrives, up to four other hosts
   may already be running, and they can all fail too.
6. `g.Go` blocks while the limit is reached, so the loop only moves on to the next host
   when a slot frees up. Check your stop condition (the failure count) before each `g.Go`
   and `break` out of the loop.

</details>

## Further reading

- *Go for DevOps* (John Doak, David Justice): ch. 8 (automating command-line tasks:
  `os/exec`, SSH, the anatomy of a change, rollouts).
- *Powerful Command-Line Applications in Go* (Ricardo Gerardi): ch. 6, "Controlling Processes"
  (`os/exec`, timeouts with `CommandContext`, signals, faking commands in tests).
- *Learning Go*, 2nd ed. (Jon Bodner): ch. 12 (concurrency: goroutines, `WaitGroup`,
  `errgroup`) and ch. 14 (the context).
- Package docs: [os/exec](https://pkg.go.dev/os/exec) (see `Cmd.Cancel`, `Cmd.WaitDelay`),
  [syscall.SysProcAttr](https://pkg.go.dev/syscall#SysProcAttr),
  [errgroup](https://pkg.go.dev/golang.org/x/sync/errgroup),
  [semaphore](https://pkg.go.dev/golang.org/x/sync/semaphore),
  [x/crypto/ssh](https://pkg.go.dev/golang.org/x/crypto/ssh),
  [knownhosts](https://pkg.go.dev/golang.org/x/crypto/ssh/knownhosts).
- Go blog: [Command PATH security in Go](https://go.dev/blog/path-security) (why
  `LookPath` returns `ErrDot`).
- [Argo Rollouts canary strategy](https://argo-rollouts.readthedocs.io/en/stable/features/canary/)
  for the same canary-then-wave idea in Kubernetes.
