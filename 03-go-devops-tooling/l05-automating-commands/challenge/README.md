# l05 challenge: `rollout`, a fleet runner that stops in time

**Type:** build to a contract. **Time:** 90-120 minutes.

The team pushes config changes to hosts with a loop in a shell script: it runs the change
on every host at once, keeps going no matter how many fail, and last month one host's
hung helper process held the script open for six hours. Replace it with a Go tool that
runs canaries first, limits concurrency, gives every host a timeout that actually ends
everything the host's command started, stops when a failure budget is spent, and reports
what happened as JSON.

You don't need real hosts. The tool runs a **local command once per host** and passes the
host name as its last argument; in production that command would be a small wrapper that
SSHes to the host or calls a deploy API. `verify.sh` supplies a fake host program that
sleeps, fails or hangs as instructed.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go build -o rollout . && ./rollout hosts.example.txt echo
```

`work/` is a module, `example.com/rollout`, with a stub `main.go` at its root and a
`vendor/` directory holding `golang.org/x/sync` (for `errgroup`), so everything builds
offline. Use the standard library plus `golang.org/x/sync`; nothing else is available.

## Contract

### Usage

```
rollout [-canaries N] [-concurrency N] [-max-failures N] [-timeout D] HOSTS_FILE COMMAND [ARG...]
```

| Flag | Default | Meaning |
|---|---|---|
| `-canaries` | `1` | the first N hosts are canaries (`0` or more) |
| `-concurrency` | `5` | most hosts running at once after the canaries (`1` or more) |
| `-max-failures` | `0` | failed wave hosts tolerated; one more stops the rollout (`0` or more) |
| `-timeout` | `30s` | limit for each host, a `time.ParseDuration` string (more than zero) |

`HOSTS_FILE` has one host per line. Leading and trailing whitespace is trimmed; empty lines
and lines starting with `#` are skipped. Any other character is part of the name, spaces
and punctuation included.

### Running a host

- For each host, run `COMMAND ARG... HOST`: the command's own arguments, then the host name
  as **one extra argument**, exactly as written in the file. Run it directly, never through
  a shell. It inherits rollout's environment and working directory.
- Capture the host's stdout and stderr **separately**.
- A host is **ok** when the command exits 0, **failed** when it exits non-zero (or can't be
  started), and **timeout** when it is still running after `-timeout`. On timeout, end the
  command **and every process it started**, and move on within about a second; keep
  whatever output it wrote before that.

### Order

1. **Canaries**: the first `-canaries` hosts (all of them, if there are fewer hosts), **one
   at a time, in file order**. If a canary is not ok, the rollout stops: no other host
   runs.
2. **Wave**: the remaining hosts, at most `-concurrency` running at once, **started in file
   order**. Count wave hosts that are not ok. As soon as that count exceeds
   `-max-failures`, start no more hosts; let the ones already running finish (or time out).

### Output

Exactly one JSON object on **stdout** (indented or not), nothing else. Progress messages
for humans go to stderr.

```json
{
  "result": "budget_exceeded",
  "succeeded": 4,
  "failed": 2,
  "skipped": 6,
  "hosts": [
    {"host": "web-01", "phase": "canary", "status": "ok", "exit_code": 0, "duration_ms": 412,
     "stdout": "deployed web-01\n", "stderr": ""},
    {"host": "web-04", "phase": "wave", "status": "failed", "exit_code": 1, "duration_ms": 57,
     "stdout": "", "stderr": "config rejected\n"},
    {"host": "web-08", "phase": "wave", "status": "skipped", "exit_code": -1, "duration_ms": 0,
     "stdout": "", "stderr": ""}
  ]
}
```

| Key | Value |
|---|---|
| `result` | `completed` (every host got its turn), `canary_failed`, or `budget_exceeded` |
| `succeeded`, `failed`, `skipped` | counts of hosts; `failed` includes timeouts |
| `hosts` | **every** host from the file, **in file order** |
| `host` | the name exactly as in the file (after trimming) |
| `phase` | `canary` for the first `-canaries` hosts, `wave` for the rest (run or not) |
| `status` | `ok`, `failed`, `timeout` or `skipped` (never started) |
| `exit_code` | the command's exit code; `-1` for `timeout`, `skipped`, or a command that couldn't start |
| `duration_ms` | integer milliseconds the host took; `0` when skipped |
| `stdout`, `stderr` | what the command wrote to each stream (empty strings when skipped) |

### Exit codes

`0` every host ok; `1` anything else (a failure, a timeout, a skipped host); `2` usage
problem, with nothing run: wrong arguments, a flag out of range, an unreadable hosts file,
a hosts file with no hosts, or a `COMMAND` that can't be found.

## Done when

```bash
cd ..             # back to challenge/
./verify.sh       # exit 0 = PASS (takes about 15 seconds)
```

`verify.sh` builds `rollout` offline from your `work/` (with `vendor/`), runs gofmt, go vet
and your tests with `-race`, then runs it against fake hosts in several scenarios: all
healthy, a failing canary, a spent failure budget, and a host that hangs while a child
process holds its output open. It measures how many hosts ran at once from the hosts' own
start and end times, checks the canary ordering, the JSON, the exit codes and the timing,
looks for host names being interpreted by a shell, and looks for processes left running
after `rollout` exits. A run that takes over 30 seconds is killed and fails.

## Rules

- No AI assistance. `go doc os/exec.Cmd`, `go doc syscall.SysProcAttr`,
  `go doc golang.org/x/sync/errgroup` and the tutorial are your references.
- Before running `verify.sh`, write a fake host of your own (a shell script that sleeps, or
  one that starts `sleep 300 &` and then waits) and watch what your tool does with it, and
  what `pgrep -af sleep` shows afterwards. Write it up in `MY-NOTES.md`.
- Don't edit `verify.sh` or `starter/`.
