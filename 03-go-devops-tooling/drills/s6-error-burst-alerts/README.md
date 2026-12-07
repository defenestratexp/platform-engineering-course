# Scripting: page on error bursts, not on every error

**Budget:** ~30m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the on-call retro, 11:20:

> We page on every single ERROR line, so a service that logs one stray timeout an hour
> wakes someone up, and a real meltdown pages two hundred times. I want one alert when a
> service crosses K errors inside a sliding window, one "clear" when it drops back, and
> nothing in between. It reads the merged event stream, which is a few hundred thousand
> lines a day, so it has to keep up.

This is a timed coding exercise in the style of a HackerRank screen. Write it in
`solve.py` (Python 3, standard library only).

## Input

Run as `python3 solve.py W K` with the event stream on **stdin**. `W` (window, seconds)
and `K` (threshold) are integers, both `>= 1`.

Each line is meant to be:

```
<timestamp> <service> <level> [<message ...>]
```

A line is **valid** when, split on whitespace, it has at least three fields, the first is
all decimal digits (whole seconds), and the third is exactly `INFO`, `WARN` or `ERROR`.
Every other line, including blank ones, is malformed: skip it and count it. Valid lines
arrive in non-decreasing timestamp order; several can share a second.

## The rule

A service's **window count** at time `t` is the number of its ERROR lines with a timestamp
`ts` where `t - W < ts <= t`. (An error exactly `W` seconds old has left the window.)

For each valid line, with timestamp `t`, in input order:

1. **Clear first.** For every service currently alerting, in service-name order (plain
   string order): if its window count at `t` is now below `K`, print
   `CLEAR <t> <service>`; it is no longer alerting. Any service's line moves the clock.
2. **Then the line itself.** If the line is an ERROR, count it for its service. If that
   service's window count at `t` is now at least `K` and it is not alerting, print
   `ALERT <t> <service> <count>` and it is alerting.

At the end of input, print `OPEN <service>` for each service still alerting, in name
order, then always one final line: `alerts <a> skipped <s>`, where `a` is the number of
ALERT lines printed and `s` the number of malformed lines.

Nothing else on stdout. Exit 0.

## Worked example

`python3 solve.py 10 3`:

```
100 checkout ERROR upstream 503
101 checkout ERROR upstream 503
103 search INFO ok
104 checkout ERROR timeout
106 checkout ERROR timeout
-- log rotated --
109 search WARN slow upstream
115 search INFO ok
116 checkout INFO request ok
```

Output:

```
ALERT 104 checkout 3
CLEAR 115 checkout
alerts 1 skipped 1
```

At 104, checkout has three errors in (94, 104]. The error at 106 changes nothing; it is
already alerting. At 115, a *search* line moves the clock: checkout's window (105, 115]
holds only the 106 error, so it clears.

## Setup

```bash
./setup.sh      # writes a practice stream to sample/events.log
python3 solve.py 60 3 < sample/events.log
```

## Grading

```bash
./verify.sh
```

Runs your program against hidden cases (junk lines, same-second bursts, a clear and a
re-alert on the same line, and 300k-line streams under a 10-second limit) and compares
the output exactly. Each case's args, input and your output are left in
`.verify-last/<case>/`.

Keep notes in `MY-NOTES.md`: the data structure behind each window, and whether your
program would still work on a stream too big to fit in memory.

## Rules

- **No AI assistance.**
- Talk through your approach before you type.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
