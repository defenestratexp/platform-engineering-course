# 00 Fundamentals: drills

Two sets of break/fix and investigation drills that sit under the fundamentals lessons. Each
drill is a directory with `README.md` (the ticket), `setup.sh`, `verify.sh`, `teardown.sh`
and `MY-NOTES.md`. Same rules as every challenge in the course: no AI assistance, narrate,
`verify.sh` is the grade (`0` pass, `1` fail, `2` not runnable).

## Git as an investigation tool (with [f03](../f03-git/))

The question behind this set: "how would you analyse hundreds of commits a week?" The good
answer starts with `git log` (`--since`, `--author`, `--grep`, `-S`, `--pretty=format`,
`--numstat`), `git shortlog`, and `git bisect run`, before any script. Each drill makes one of
those the only sensible move.

Every drill builds a throwaway repo under `work/` with a scripted history: fixed authors,
dates and content, so the commit hashes are the same on every machine.

**Answers are hashed, not stored.** For the question drills (`answers.txt`), `verify.sh`
holds only sha256 hashes of the normalised answers: text is compared case- and
space-insensitively, and commit hashes are resolved in the drill repo first, so 7 hex digits
are enough. Don't read `build.py` before you're done; it's the history script, and it gives
the game away.

| Topic | Drill | Budget | What you're handed |
| --- | --- | --- | --- |
| The object model | every drill: say what a branch, HEAD and a merge commit *are* before you move them | | |
| git log as a query language | [r3 What happened in payments last week](r3-log-forensics/) | ~30m | a head of engineering who wants numbers for a week |
| log, pickaxe and blame | [r4 Who set the gateway timeout to 30 s?](r4-pickaxe-config/) | ~20m | a config value and an incident review |
| blame, log -L, diff ranges | [r8 Where did the 30-cent fee come from?](r8-blame-and-ranges/) | ~25m | a business rule nobody remembers, and a release branch |
| git bisect | [r1 Totals are off by a cent](r1-bisect-run/) | ~30m | 190 commits, a failing test, and a stretch that doesn't build |
| Undo and recovery | [r2 My commits are gone](r2-reflog-recover/) | ~20m | an empty `git log` where three commits used to be |
| Undo and recovery | [r5 Pull batch-send out of main, now](r5-revert-merge/) | ~20m | a bad merge on a protected, shared main |
| Rebase vs merge | [r6 Bring your branch up to date](r6-rebase-conflict/) | ~25m | a PR that must rebase onto a moved main, with conflicts |
| Parsing git output | [r7 A weekly churn report, in Python](r7-log-stats-script/) | ~35m | write it; 20,000 commits in under 10 s, hostile metadata |

Needs `git` 2.30+ and `python3`; nothing outside each drill's own `work/` directory. The repos
are built with your global git config switched off (no hooks, no signing); when *you* commit
in them, your own config applies. Shared code: `lib/gitrepo.py` builds the histories and
checks hashed answers; r7 uses the `lib/scripting.py` grader.

## Linux internals: one layer below the logs (with [f01](../f01-shell-linux/), [f02](../f02-networking/), [f04](../f04-containers/))

"The logs say nothing, now what?" A binary that won't start, a segfault with no output,
OOMKilled vs evicted vs disk full, a hang, conntrack. Each drill is built so the logs really
do say nothing and the answer is in the kernel's log, the process's syscalls, its libraries,
its file descriptors, its cgroup or its sockets. The opening move of every one is the same:
narrate a USE check (utilisation, saturation, errors) before you touch anything.

| Topic | Drill | Budget | What you're handed |
| --- | --- | --- | --- |
| Binaries and libraries | [e4 The vendor binary won't start](e4-binary-wont-start/) | ~25m | exit 127 from cron; "the file is right there" |
| strace | [e6 The export worker never finishes](e6-hung-worker/) | ~25m | a worker that logs "started" and then nothing, at 0% CPU |
| The kernel's log, core dumps and gdb | [e5 The month-end tool dies and says nothing](e5-silent-segfault/) | ~30m | an empty report and an exit status |
| File descriptors and lsof | [e7 The disk is full, and du says it isn't](e7-disk-full-du-disagrees/) | ~20m | df 100%, du a few hundred KB, no restarts allowed |
| File descriptors and lsof | [e8 The API dies every afternoon](e8-too-many-open-files/) | ~30m | empty replies, then hangs; "restart quotes at lunch" |
| Memory, OOM killer, cgroups | [e9 The month-end job keeps dying](e9-k8s-oomkilled-evidence/) | ~30m | k3d: a Job restarting all morning; "the node is evicting us" |
| Namespaces, cgroups, the runtime | [e10 The pricing pod is never Ready](e10-k8s-distroless-no-shell/) | ~30m | k3d: distroless, 0/1 Ready, `kubectl exec` has no shell |
| Networking from the node | [e11 Checkout times out at random](e11-conntrack-full/) | ~35m | most new connections time out; the service is idle |

Where they run: e4, e6-e8 and e11 use Docker containers, so nothing on your machine itself is
broken. e5 runs directly as your user (gcc, gdb; `sudo` to read the kernel log). e9 and e10
use the k3d `practice` cluster (namespaces `drill-e9`, `drill-e10`). **e11 changes one
host-wide kernel setting while it runs** (it cannot be set per container); its README says
which, the safety check it does first, and that `teardown.sh` restores the saved value. Run
each drill's `teardown.sh` when done.
