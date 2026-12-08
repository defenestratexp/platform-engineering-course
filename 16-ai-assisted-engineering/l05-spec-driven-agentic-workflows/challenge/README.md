# l05 challenge: a spec runner

**Type:** build to a contract. **Time:** 3-4 hours. **Needs:** Go 1.25+. Offline, no
model involved.

The platform team is moving agentic coding onto specs: every feature gets a committed
spec with requirements, acceptance criteria and a task graph, agents work task by task,
and each commit says which task it was for and which intent file drove it. Two things
went wrong in the pilot. An agent was handed a spec where two tasks depended on each
other, and spent an afternoon (and a lot of tokens) going round in circles. And when a
regulated criterion quietly started failing, nobody could say which commit, or which
instruction, broke it.

The team wants a small tool that runs **before any agent does**: it rejects a spec that
can't be executed or traced, schedules the tasks a fixed pool of agents can work, and
afterwards reads the git history to say which commit satisfied each acceptance criterion
and which one broke it. Build it.

## Setup

```bash
./setup.sh        # copies starter/ to work/ (git-ignored). Work only in work/.
cd work
go run . -spec spec.md -parallel 2 -log gitlog.json   # the stub says "not implemented"
```

`work/` is a module, `example.com/specrun`: a stub `main.go`, a sample `spec.md` (the
deploy-freeze feature from the tutorial) and a sample `gitlog.json`. It must stay a
`main` package at the module root. Standard library only.

## Command line

```
specrun -spec FILE [-parallel N] [-approve IDS] [-log FILE]
```

| Flag | Meaning |
|---|---|
| `-spec` | the spec file (required) |
| `-parallel` | how many tasks may run at once (default 1, must be at least 1) |
| `-approve` | task IDs a person has approved; repeatable, and each value may be a comma-separated list |
| `-log` | a git log export (below); when given, the report includes the lineage record |

**Exit codes:** `0` the spec is valid, `1` the spec has problems, `2` a usage error:
no `-spec`, a file that can't be read, `-parallel` below 1, a `-log` file that isn't a
JSON array of commits, or (for a valid spec) an `-approve` ID that isn't a task in the
spec. On `0` and `1` the report is written to stdout as **one JSON object**; on `2`
write a message to stderr (stdout doesn't matter).

## The spec format

Markdown, read line by line. Trailing spaces and `\r` are ignored. Line numbers count
from 1.

- A line starting with `## ` starts a section. `## Requirements` and `## Tasks` (any
  case) are the two that matter; any other `## ` section, and everything before the
  first `## `, is ignored entirely.
- **In Requirements:**
  - `### <REQ-ID>: <title>` starts a requirement. Any other line starting with `### ` is
    a syntax error.
  - A line starting with `- AC-` is an acceptance criterion of the current requirement,
    and must be exactly `- <AC-ID> (<TestName>): <text>` or `- <AC-ID>: <text>` (the
    second form has no test). `<TestName>` is `Test` followed by letters, digits or `_`.
    A malformed criterion line, or one before the first `###` requirement of the
    section, is a syntax error.
  - Every other line is free text (the EARS statement, notes, plain bullets).
- **In Tasks:**
  - `### <TASK-ID>: <title>` starts a task. Any other `### ` line is a syntax error.
  - A line `- <key>: <value>` where `<key>` is lower-case letters is a field of the
    current task. The keys are `implements`, `covers`, `depends` (comma-separated ID
    lists; spaces around items and empty items are ignored), `estimate` (a positive
    integer, default 1) and `checkpoint` (`yes` or `no`, default `no`). An unknown key,
    a bad `estimate` or `checkpoint` value, or a field before the first `###` task of
    the section, is a syntax error. A field may repeat: lists are combined, and for
    `estimate` and `checkpoint` the last value wins.
  - Every other line is free text (including `- Note: ...`, whose key isn't lower case).
- IDs: `REQ-`, `AC-` or `TASK-`, then a letter or digit, then letters, digits, `.` or
  `-` (`REQ-1`, `AC-2.1`, `TASK-auth-3`).

If there is any syntax error, the problems are **only** the syntax errors, one per bad
line: `{"code": "syntax", "line": N}`.

## Validation

Otherwise check everything below and report every problem found (in any order):

| Code | When | Fields |
|---|---|---|
| `duplicate-id` | an ID is defined more than once (once per ID). The **first** definition counts; everything under a duplicate heading, and a duplicate criterion, is ignored | `id` |
| `no-criteria` | a requirement has no acceptance criteria | `id` (the requirement) |
| `untestable-criterion` | a criterion names no test | `id` (the criterion) |
| `untraced-task` | a task implements no requirement | `id` (the task) |
| `unknown-ref` | a task's `implements`, `covers` or `depends` names an ID that isn't defined as that kind (once per task and ID) | `id` (the task), `ref` |
| `foreign-criterion` | a task covers a defined criterion whose requirement it doesn't implement | `id` (the task), `ref` (the criterion) |
| `orphan-criterion` | no task covers the criterion | `id` (the criterion) |
| `cycle` | tasks that depend on each other, directly or not, or a task that depends on itself. One problem per strongly connected group, ignoring dependencies on unknown tasks | `ids`: the tasks in the group, in spec order |

Each problem is an object `{"code", "id", "ref", "ids", "line"}`; leave out (or leave
empty) the fields a code doesn't use. With any problem, the report is
`{"valid": false, "problems": [...]}` and the exit code is 1. No plan, no matrix.

## The report for a valid spec

```json
{
  "valid": true,
  "problems": [],
  "plan": {"parallel": 2, "makespan": 5,
           "schedule": [{"task": "TASK-1", "start": 0, "end": 2}, ...],
           "blocked": ["TASK-4", "TASK-5"]},
  "matrix": [{"requirement": "REQ-1", "criterion": "AC-1.1",
              "test": "TestFreezeRejectsDeploy", "tasks": ["TASK-2"]}, ...],
  "lineage": {"criteria": [...], "untraced": [...]}
}
```

### `plan`: human checkpoints and the schedule

- A task with `checkpoint: yes` that isn't in `-approve` is **blocked**, and so is every
  task that depends on a blocked task, directly or not. `blocked` lists them in spec
  order (an empty list when none). Blocked tasks are not scheduled.
- Schedule the rest on `parallel` workers. Time starts at 0; a task takes `estimate`
  units. At each moment (0, then each time a running task ends): first, the tasks
  ending at that moment finish; then, while a worker is free, start the first task **in
  spec order** that hasn't started and whose dependencies have all finished. Then move
  to the next moment a running task ends.
- `schedule` has one `{"task", "start", "end"}` per scheduled task (any order).
  `makespan` is the latest `end` (0 if nothing is scheduled). `parallel` echoes the flag.

### `matrix`: traceability

One row per criterion, in spec order: its requirement, ID, test, and `tasks`, the tasks
that cover it, in spec order.

### `lineage`: which commit satisfied each criterion (only with `-log`)

The log file is a JSON array of commits, **in git log order (newest first)**. That
order is the history; the `time` fields are author dates and can be in any order.

```json
[{"sha": "52ad0b4", "author": "dev-05", "time": "2026-11-18T11:05:00Z",
  "message": "Record override tickets\n\nTask: TASK-5\nIntent: specs/deploy-freeze/tasks.md",
  "checks": {"TestBreakGlassAudited": "pass", "TestBreakGlassAllowed": "pass"}}]
```

`checks` are the test results CI recorded for that commit. Only `pass` and `fail` are
results; anything else (`skip`, ...) is ignored.

**Trailers.** Split the message into paragraphs at blank (or whitespace-only) lines.
If there is more than one paragraph, and **every** line of the last paragraph has the
form `Key: value` (a key of letters, digits and `-` starting with a letter, then `: `,
then a non-empty value), those lines are the commit's trailers. Otherwise it has none.
Keys match without regard to case. A commit's **tasks** are its `Task` trailer values
that are tasks in the spec, in trailer order; its **intent** is its first `Intent`
trailer value, or `""`.

For each criterion (in spec order), with its test and the tasks that cover it, walk the
commits from oldest to newest:

- `satisfied_by`: the first commit whose result for the test is `pass` **and** which
  names one of the covering tasks: `{"commit": sha, "task": the first of its tasks
  that covers the criterion, "intent": its intent}`. A pass in a commit that doesn't
  name a covering task doesn't count. `null` if there is none.
- `status`: `unsatisfied` if `satisfied_by` is null. Otherwise `satisfied` if the
  newest result for the test is `pass`, else `regressed`.
- `broken_by`: for `regressed` only, the first commit after the newest `pass` whose
  result is `fail`: `{"commit": sha, "intent": its intent}`. Otherwise `null`.

Each entry is `{"criterion", "test", "status", "satisfied_by", "broken_by"}`.
`untraced` lists the commits with no intent and no tasks, oldest first.

With the sample data, `AC-2.2` comes out `regressed`, broken by `7f3c9e1`, whose intent
is a house-rules prompt and which names no task at all.

## Done when

```bash
cd ..
./verify.sh       # exit 0 = PASS, a few seconds
```

`verify.sh` builds `work/`, checks gofmt and vet, and runs your binary against specs
and logs of its own: a valid spec scheduled with 1, 2 and 3 workers with and without an
approved checkpoint, the matrix, a three-task cycle and a self-dependency, all six
traceability problems, duplicate IDs, nine syntax errors, a lineage history with
case-insensitive trailers, a fake trailer block, a commit that only looks like it names
a task, skipped tests and a regression after a fix, and five usage errors.

## Rules

- No AI assistance. The tutorial, `go doc regexp`, `go doc flag`, `git help
  interpret-trailers` and a graph-algorithms reference for strongly connected
  components are your references.
- Write your own tests with specs you design to break it. The sample spec is valid; the
  grader's aren't.
- Don't edit `verify.sh` or `starter/`.
