# f01 Shell and Linux essentials

By the end you can explain what the kernel and the shell actually do when you run a command,
stop a process cleanly, write a Bash script whose exit codes and output another program can
rely on, and find the process, file or port behind a symptom.

## Why it matters on a platform team

Containers, Kubernetes probes, CI steps and init systems all talk to your code through the
same few Linux mechanisms: exit codes, signals, file descriptors and environment variables. A
pod that takes 30 seconds to stop, a CI step that "passed" while its pipeline failed, a hook
that can't read its own config: each is one of these mechanisms misunderstood. Get them exact
now and those bugs become obvious later.

## Concepts

### Processes and PIDs

A **process** is a running program: an address space, a set of open files, credentials (user
and group IDs), a current directory, an environment, and a **PID** (process ID), a number the
kernel hands out. Every process except PID 1 has a parent, recorded as its **PPID**.

New processes are made in two steps:

1. **fork**: the parent is duplicated. The child is a copy with a new PID; it shares the
   parent's open files.
2. **exec**: the child replaces its program with a new one. The PID, open files, current
   directory and environment survive the exec. The code and memory do not.

When you type `grep foo app.log`, the shell forks, the child sets up any redirections, then
execs `grep`. The shell then **waits** for the child and collects its **exit status**. A
child that has exited but hasn't been waited for is a **zombie** (state `Z` in `ps`): it
holds no memory, just a slot in the process table with its exit status. A process whose
parent dies is **reparented**, usually to PID 1 (or to a "subreaper" such as a systemd user
manager), which must then wait for it. That is why PID 1 has special duties, which matters a
lot in containers (see f04).

Processes are also grouped. A **process group** is the set of processes in one pipeline or
job; its ID (**PGID**) is usually the PID of the first process in it. A **session** is a set
of groups attached to one terminal. When you press Ctrl-C, the terminal sends `SIGINT` to the
whole *foreground process group*, not just to one process. That is why Ctrl-C stops every
stage of `tail -f log | grep x | sort`.

```bash
ps -o pid,ppid,pgid,stat,etime,cmd -p $$        # this shell
ps -eo pid,ppid,pgid,stat,cmd --forest | less   # everything, as a tree
ls /proc/$$/                                     # the kernel's live view of one process
cat /proc/$$/status | head -12
```

`/proc/<pid>/` is not a real directory on disk. The kernel generates it on read. `cmdline`,
`environ`, `cwd`, `exe`, `fd/` and `status` are the most useful entries.

### Signals

A **signal** is a small asynchronous notification the kernel delivers to a process. Each one
has a default action (terminate, terminate and dump core, stop, continue, or ignore). A
process can **catch** most signals by installing a handler, or ignore them. Two it can never
catch or ignore: `SIGKILL` (9) and `SIGSTOP` (19).

| Signal | Number | Usual sender | Default | Meaning by convention |
|---|---|---|---|---|
| `SIGHUP` | 1 | terminal closed; admins | terminate | "your terminal went away", or "reload config" for daemons |
| `SIGINT` | 2 | Ctrl-C | terminate | interrupted by the user |
| `SIGQUIT` | 3 | Ctrl-\ | core dump | quit and leave a core (Go prints all goroutine stacks) |
| `SIGKILL` | 9 | `kill -9`, OOM killer | terminate | uncatchable; the process gets no chance to clean up |
| `SIGPIPE` | 13 | kernel | terminate | you wrote to a pipe nobody reads any more |
| `SIGTERM` | 15 | `kill`, systemd, `docker stop`, kubelet | terminate | please shut down cleanly |
| `SIGCHLD` | 17 | kernel | ignore | one of your children changed state |

**TERM vs KILL.** `SIGTERM` is a request. The process can finish in-flight work, flush
buffers, remove temp files and exit. `SIGKILL` is the kernel removing the process: no handler
runs, buffered output is lost, lock and temp files stay behind. Every orderly shutdown in the
stack follows the same pattern: send `TERM`, wait a grace period, then send `KILL`.
`docker stop` waits 10 seconds by default; Kubernetes waits `terminationGracePeriodSeconds`
(30 by default). If your process ignores `TERM`, every deploy and every node drain waits the
full grace period and then kills it anyway.

When a process dies from a signal, the shell reports its status as **128 + the signal
number**: 130 for `SIGINT`, 137 for `SIGKILL`, 141 for `SIGPIPE`, 143 for `SIGTERM`. An exit
code of 137 in a pod's last state almost always means "killed by `SIGKILL`", very often by
the out-of-memory killer.

**`trap` in Bash.** `trap 'commands' SIGNAL...` runs the commands when the signal arrives.
Two special names:

- `EXIT`: runs when the shell exits for any reason: end of script, `exit`, an error under
  `set -e`, and (in current Bash) death by a fatal signal it hasn't trapped. This is where
  cleanup belongs.
- `ERR`: runs whenever a command fails (the same cases where `set -e` would exit).

```bash
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
```

That one line is the right default for any script that makes a temp file. Two mechanisms
catch people out:

1. **A trap does not interrupt a foreground command.** Bash only runs trap handlers between
   commands. If the script has trapped `TERM` and is running `sleep 300` (or a `curl` that
   hangs) when the signal arrives, the handler waits until `sleep` finishes. (An *untrapped*
   `TERM` kills Bash at once, runs the `EXIT` trap, and leaves `sleep` running as an orphan.) If you need the script to react
   immediately, run the long command in the background and `wait` for it: the `wait`
   builtin *is* interrupted by a trapped signal.

   ```bash
   trap 'echo "stopping"; kill "$child" 2>/dev/null; exit 143' TERM
   long_running_thing & child=$!
   wait "$child"
   ```

2. **A trap that doesn't exit means the script carries on.** `trap cleanup TERM` where
   `cleanup` only deletes files will delete the files and then continue with the next line,
   so the script ignores the signal. Either exit in the handler (`exit 143` keeps the
   conventional status) or trap only `EXIT` and let the signal do its default job.

Signals are sent with `kill`, which despite the name sends any signal:

```bash
kill 4242            # SIGTERM to PID 4242
kill -s HUP 4242     # by name
kill -TERM -- -4242  # a negative number means "process group 4242": every process in it
pkill -TERM -f 'python3 worker.py'   # by matching the command line (be precise!)
```

### Exit codes

Every process ends with an **exit status**, an integer from 0 to 255. Zero means success.
Everything else means some kind of failure, and the program decides what each number means.
Common conventions:

| Code | Meaning |
|---|---|
| 0 | success |
| 1 | general failure |
| 2 | wrong usage (bad option, missing argument); also used by `grep` for "error" |
| 126 | found the file but couldn't execute it (permissions, or not a binary) |
| 127 | command not found |
| 128+n | killed by signal n |

`$?` holds the status of the last command. `if`, `&&`, `||`, `while` and `!` all branch on it.
Exit statuses are the contract between programs: your CI runner, `systemd`, a Kubernetes exec
probe and `make` know nothing about your program except this one number.

`grep` is a good model of a careful contract: 0 means "found a match", 1 means "ran fine, no
match", 2 means "something went wrong". A health check script should be just as deliberate,
so that the caller can tell "unhealthy" from "the check itself is broken".

### `set -euo pipefail`, and what it doesn't do

By default Bash keeps going after a failed command. Three options change that:

- `set -e` (errexit): exit when a command fails. **Not** inside an `if` or `while` condition,
  not on the left of `&&` or `||`, not after `!`, and not for a failure masked by another
  command. `local out=$(false)` succeeds, because the status is the status of `local`. Write
  `local out; out=$(false)` instead.
- `set -u` (nounset): using an unset variable is an error instead of an empty string. It
  turns a typo like `rm -rf "$BULD_DIR/"` into an error instead of `rm -rf /`. Use
  `${1:-}` or `${VAR:-default}` when unset is genuinely fine.
- `set -o pipefail`: a pipeline's status is the status of the *last command that failed*,
  instead of the status of the last command. Without it, `cat missing.log | wc -l` prints
  `0` and exits 0.

`PIPESTATUS` shows every stage's status. Here is the one pipefail surprise worth memorising:

```bash
$ yes | head -1 >/dev/null; echo "${PIPESTATUS[@]}"
141 0
```

`head` exited after one line, so the next write by `yes` raised `SIGPIPE` (128 + 13). Under
`pipefail` that pipeline fails. Whenever a reader stops early on purpose (`head`, `grep -q`),
expect this and decide whether you care.

### Permissions and ownership

Every file has an owner (a UID), a group (a GID) and nine mode bits: read, write, execute for
**u**ser, **g**roup and **o**thers. The kernel checks exactly one set: if you are the owner,
it uses the user bits and stops; else if you are in the group, the group bits; else the
other bits. That is why a file with mode `0077` can't be read by its own owner.

The same bits mean different things on a directory:

| Bit | On a file | On a directory |
|---|---|---|
| `r` | read the contents | list the names in it |
| `w` | change the contents | create, delete or rename entries in it |
| `x` | execute it | enter it and reach things inside it by name |

So deleting a file needs write permission on the *directory*, not the file. And to open
`/srv/app/conf/app.yaml` you need `x` on every directory in the path.

Octal is three bits per digit: `r`=4, `w`=2, `x`=1. `0640` is `rw-r-----`. The **umask** is
a mask of bits removed from new files: with umask `022`, a new file is `0644` and a new
directory `0755`. Running a script needs both `x` (to exec it) and `r` (the interpreter has to
read it). `./run.sh: Permission denied` with exit status 126 means the `x` bit is missing;
`bash run.sh` would still work because then Bash only reads it.

```bash
stat -c '%A %a %U:%G %n' /etc/passwd /etc/shadow
umask
install -m 0600 /dev/null ~/secret.txt && ls -l ~/secret.txt
```

Root (UID 0) skips most of these checks. Containers commonly run as root, which is why a
non-root container image is a separate decision (f04).

### File descriptors, standard streams and redirection

A process doesn't read "files"; it reads **file descriptors** (FDs), small integers that index
its table of open files. Three are set up by convention before your program starts:

- `0` stdin, `1` stdout, `2` stderr.

Programs write results to stdout and diagnostics to stderr, so that `prog > out.txt` captures
the results while errors still reach your terminal. If your script prints warnings to stdout,
every caller that parses its output will break.

The shell sets up redirections in the child after `fork` and before `exec`, **left to right**:

```bash
cmd > out.log 2>&1      # fd1 -> out.log, then fd2 -> wherever fd1 points now (out.log)
cmd 2>&1 > out.log      # fd2 -> wherever fd1 points now (the terminal), then fd1 -> out.log
cmd 2>/dev/null         # throw diagnostics away
cmd >>out.log           # append
cmd < input.txt         # stdin from a file
cmd <<'EOF'             # a here-doc: stdin from the text below; quoting EOF disables $expansion
literal $text
EOF
exec 3< config.txt      # open fd 3 in the current shell; read with: read -r line <&3
```

`ls -l /proc/$$/fd` shows what this shell's descriptors point at.

### Pipes

`a | b` makes a kernel **pipe** (a small in-memory buffer, 64 KiB by default on Linux),
connects `a`'s stdout to its write end and `b`'s stdin to its read end, and starts **both
processes at the same time**. A pipeline is concurrent, not a sequence of steps. If `b` is
slow, the buffer fills and the kernel pauses `a`'s writes. If `b` exits, `a`'s next write gets
`SIGPIPE`. When `a` exits and closes its end, `b` reads end-of-file.

Each stage is a separate process. In Bash, a `while read` loop on the right of a pipe runs
in a subshell, so variables it sets are gone when the loop ends:

```bash
count=0
printf 'a\nb\n' | while read -r _; do count=$((count+1)); done
echo "$count"   # 0
while read -r _; do count=$((count+1)); done < <(printf 'a\nb\n')
echo "$count"   # 2  (process substitution keeps the loop in this shell)
```

Every external command in a loop is a fork and an exec. A loop that runs `echo "$line" | cut`
on each of 100,000 lines starts 200,000 processes and takes minutes. Let `awk` read the whole
stream once instead.

### Environment variables

The **environment** is a list of `NAME=value` strings the kernel copies into a process when
it execs. A shell has its own variables too; only **exported** ones go into the environment
of the commands it starts.

```bash
FOO=1; bash -c 'echo "child sees: ${FOO:-nothing}"'   # nothing
export FOO; bash -c 'echo "child sees: $FOO"'          # 1
BAR=2 bash -c 'echo "$BAR"'                            # set for one command only
env -i PATH=/usr/bin bash -c env                       # start with an empty environment
tr '\0' '\n' < /proc/$$/environ | head                 # what a process was started with
```

The environment flows one way: parent to child, copied at exec. A child can never change its
parent's environment, which is why a script that `export`s something has no effect on the
shell that ran it unless you `source` it. And `/proc/<pid>/environ` shows the environment at
exec time, not later changes. This is exactly how containers and pods get configuration: the
runtime builds an environment and execs your process with it.

### Finding things

| Question | Tool |
|---|---|
| Which files match a name, age or size? | `find /var/log -name '*.log' -mtime -1 -size +10M` |
| Which files contain a string? | `grep -rn --include='*.yaml' 'replicas:' .` |
| What is listening on a port, and which process? | `ss -ltnp` (TCP listen, numeric, processes; needs root to see other users' processes) |
| Which connections are open? | `ss -tnp state established` |
| What is this process? | `ps -o pid,ppid,user,stat,etime,cmd -p <pid>`, `ls -l /proc/<pid>/cwd /proc/<pid>/exe` |
| Which process has this file or port open? | `lsof /path/to/file`, `lsof -i :8080`, `lsof -p <pid>` |
| Why is the disk full when `du` disagrees with `df`? | `lsof +L1`: deleted files still held open |
| Find processes by name | `pgrep -a nginx` |

`find ... -exec cmd {} +` runs `cmd` with many paths at once (one process per batch) where
`-exec cmd {} \;` runs one process per file. Pair `find -print0` with `xargs -0` so names
with spaces don't split.

## Try it

1. **Watch fork, exec and wait.** In one terminal run `bash -c 'echo "shell $$"; sleep 600'`.
   In another, `ps -o pid,ppid,pgid,stat,cmd --forest -p $(pgrep -d, -f 'sleep 600')`, then
   look at the parent too. Bash forked a child that exec'd `sleep`.

2. **TERM vs KILL, and trap.** Save this as `/tmp/t.sh`:

   ```bash
   #!/usr/bin/env bash
   tmp=$(mktemp); echo "made $tmp"
   trap 'echo "cleanup"; rm -f "$tmp"' EXIT
   sleep 600 & wait $!
   ```

   Run `bash /tmp/t.sh &`, then `kill %1`. You should see `cleanup`, and `echo $?` after
   `wait %1` shows 143. Repeat with `kill -9 %1`: no cleanup, status 137, and the temp file is
   still there (`ls /tmp/tmp.*`). Remove it. Now add the line `trap 'exit 143' TERM`,
   replace `sleep 600 & wait $!` with a plain `sleep 20`, run it in the background again and
   send `TERM` to the script's PID only (`kill <pid>`, not `kill %1`, which signals the whole
   job). Nothing happens until `sleep` ends: the handler is deferred.

3. **Pipefail.** Compare `bash -c 'cat /nope | wc -l; echo "status $?"'` with
   `bash -o pipefail -c 'cat /nope | wc -l; echo "status $?"'`.

4. **Redirection order.** `ls /etc/hostname /nope > /tmp/o 2>&1; cat /tmp/o`, then
   `ls /etc/hostname /nope 2>&1 > /tmp/o; cat /tmp/o`. Explain the difference out loud.

5. **Ports.** `python3 -m http.server 8099 --bind 127.0.0.1 &`, then `ss -ltnp | grep 8099`
   and `lsof -i :8099`. `kill %1` when done.

6. **Permissions on directories.** `mkdir -p /tmp/p/d && touch /tmp/p/d/f && chmod 0644 /tmp/p/d`,
   then `ls /tmp/p/d` (works: `r`), `cat /tmp/p/d/f` (fails: no `x`). `chmod 0755 /tmp/p/d`
   and `rm -r /tmp/p`.

## Common mistakes

- **`trap ... TERM` that never exits.** The handler runs and the script keeps going. Symptom:
  `docker stop` takes the full 10 seconds and the exit code is 137.
- **Expecting a trap to interrupt `sleep` or `curl`.** It runs after the command finishes.
  Use `cmd & wait $!`.
- **Writing diagnostics to stdout.** The caller's parser chokes on `warning: ...` in the
  middle of the data.
- **Printing partial output and then failing.** A caller sees half a report and exit 2.
  Validate inputs first, then produce output.
- **`local x=$(cmd)` under `set -e`.** The failure is swallowed (status of `local` is 0).
- **Pipelines without `pipefail`.** `curl ... | jq .` "succeeds" when `curl` failed.
- **`cmd 2>&1 > file`.** Errors still go to the terminal. Order matters.
- **`chmod 777` to fix "Permission denied".** Find which check failed (which bit, on which
  path component, for which user) with `namei -l /full/path` and fix that.
- **`kill -9` first.** You lose the cleanup and any chance of a useful log line. TERM first,
  wait, then KILL.
- **Forking per line.** `while read l; do echo "$l" | awk ...; done` on a large file.

## Check yourself

1. A script traps `TERM` with a handler that only removes a temp file. What happens when it
   gets `SIGTERM` in the middle of its work?
2. A container's last exit code is 137. What happened, and what are two common causes?
3. Why does `cat missing | sort | head` exit 0 without `pipefail`?
4. You can `ls` a directory but can't `cat` a file in it, even though the file is mode 0644.
   What's missing?
5. What's the difference between `cmd >log 2>&1` and `cmd 2>&1 >log`?
6. A child process runs `export DEBUG=1`. Does its parent see `DEBUG`? Why not?

<details>
<summary>Answers</summary>

1. The handler deletes the file and then the script **continues** from where it was, so the
   signal is effectively ignored. Exit in the handler, or trap `EXIT` for cleanup and leave
   `TERM` to its default action.
2. Killed by signal 9 (128 + 9). Usually the kernel's OOM killer (memory limit hit), or the
   runtime sending `SIGKILL` after the grace period because the process didn't exit on `TERM`.
3. A pipeline's status is the last command's status, and `head` succeeded. `pipefail` makes
   it the status of the last failing stage.
4. The `x` (search) bit on the directory. `r` lets you list names; `x` lets you reach the
   inodes behind them.
5. Redirections apply left to right. The first sends both streams to `log`. The second points
   stderr at the terminal (where stdout pointed at that moment), then moves stdout to `log`.
6. No. The environment is copied from parent to child at exec time and only flows downward.

</details>

## Further reading

- *The Linux Command Line* (William Shotts), 2nd ed.: ch. 6 (redirection), ch. 9
  (permissions), ch. 10 (processes), ch. 11 (the environment), ch. 24-27 and 33 (writing
  scripts, flow control).
- *How Linux Works* (Brian Ward), 3rd ed.: ch. 2 (basic commands), ch. 8 (processes and
  resource utilization).
- Bash Reference Manual: [The Set Builtin](https://www.gnu.org/software/bash/manual/html_node/The-Set-Builtin.html),
  [Signals](https://www.gnu.org/software/bash/manual/html_node/Signals.html),
  [Redirections](https://www.gnu.org/software/bash/manual/html_node/Redirections.html),
  [Bourne Shell Builtins (`trap`)](https://www.gnu.org/software/bash/manual/html_node/Bourne-Shell-Builtins.html).
- Man pages: `signal(7)`, `kill(1)`, `pipe(7)`, `credentials(7)`, `path_resolution(7)`,
  `proc(5)`, `ss(8)`, `lsof(8)`.
