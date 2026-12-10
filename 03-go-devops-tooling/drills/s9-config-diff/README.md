# Scripting: what actually changed in the config

**Budget:** ~25m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the change-review channel, 09:40:

> The deploy tool renders each service's config to JSON, and the PR shows a 600-line
> textual diff because someone re-sorted the keys. I don't care about whitespace or key
> order. I want to know which *settings* changed, by path, like `env.LOG_LEVEL` or
> `hosts[0].port`, and I want the exit code to tell CI whether anything changed at all.

This is a timed coding exercise in the style of a live coding screen. Write it in
`solve.py` (Python 3, standard library only).

## Input

Run as `python3 solve.py OLD.json NEW.json`. Each file holds one JSON document whose top
level must be an object.

## Rules

Compare the two documents recursively, starting at the top-level objects:

- **Two objects:** a key only in OLD is **removed**, a key only in NEW is **added**, a key
  in both is compared recursively. Key order never matters.
- **Two arrays:** compared position by position. Index `i` present in both is compared
  recursively; an index only OLD has is removed, one only NEW has is added.
- **Different JSON types** at the same path (object vs scalar, array vs object, number vs
  string, ...) are one **changed** entry for that path, never recursed into. `true` and
  `false` are booleans, not numbers: `1` vs `true` is a change, and so is `0` vs `false`.
  `null` is its own type.
- **Two scalars of the same type:** changed if their values differ. Numbers compare by
  value, so `1` and `1.0` are equal.
- An added or removed object or array is **one** entry at its own path, not one per leaf.

**Paths:** object keys are joined with `.`; array indices are written `[i]`. Examples:
`replicas`, `env.LOG_LEVEL`, `ports[1]`, `hosts[0].port`, `matrix[1][2]`. (Keys never
contain `.`, `[` or `]`.)

## Output

One line per difference, sorted by path, where a path is compared component by component:
keys as strings (plain code-point order, so `Z` sorts before `a`), indices as integers (so
`[2]` sorts before `[10]`), and a path sorts before any path it is a prefix of.

```
+ <path> = <new value>
- <path> = <old value>
~ <path>: <old value> -> <new value>
```

Values are printed as JSON, the way Python's `json.dumps(value, sort_keys=True)` prints them.
Then always one final line: `added <A> removed <R> changed <C>`.

**Exit codes:** `0` if the documents are the same, `1` if there is at least one difference
(like `diff`). If either file can't be read, isn't valid JSON, or its top level isn't an
object: print an error to **stderr**, nothing to stdout, and exit `2`.

## Worked example

`sample/old.json` vs `sample/new.json` (written by `./setup.sh`):

```
~ env.FEATURE_X: false -> true
~ env.LOG_LEVEL: "info" -> "debug"
+ env.TRACE_SAMPLE = 0.1
~ image.tag: "2.3.1" -> "2.4.0"
- ports[1] = 9090
- probes.liveness = {"path": "/healthz", "period": 10}
+ probes.startup = {"failures": 30, "path": "/healthz"}
~ replicas: 3 -> 4
added 2 removed 2 changed 4
```

Exit code `1`. `probes.liveness` disappeared as a whole, so it is one removal, printed with
its whole value.

## Setup

```bash
./setup.sh
python3 solve.py sample/old.json sample/new.json; echo "exit=$?"
```

## Grading

```bash
./verify.sh
```

Runs your program against hidden cases (identical files, empty objects, type changes,
`true` vs `1`, nested arrays, bad JSON, a 20k-service document with a 10-second limit) and
compares stdout **and the exit code** exactly. Each case's arguments, input files and your
output are left in `.verify-last/`.

Keep notes in `MY-NOTES.md`. Be ready to say out loud why `1 == True` in Python bites here,
and how you'd handle arrays where order doesn't matter (a list of hosts, say).

## How to work

- **No AI assistance.**
- Restate the problem and name your data structure before you type.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
