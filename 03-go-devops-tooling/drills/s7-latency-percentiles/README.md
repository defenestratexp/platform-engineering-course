# Scripting: which endpoint is actually slow

**Budget:** ~20m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the SLO review, 14:00:

> The dashboard says the API's average latency is 60 ms, and users say checkout hangs.
> Averages hide the tail. Give me something I can pipe an nginx access log into that
> prints p50, p95 and p99 per endpoint, worst p99 first. No numpy on the bastion, so
> standard library only.

This is a timed coding exercise in the style of a live coding screen. Write it in
`solve.py` (Python 3, standard library only).

## Input

Run as `python3 solve.py` with the log on **stdin**. No arguments. Each line is meant to be
nginx's `combined` format with the request time appended:

```
<ip> - <user> [<time>] "<method> <target> <protocol>" <status> <bytes> "<referer>" "<user agent>" <request_time>
```

A line is **valid** only if both hold:

1. It contains a double-quoted request (the text between the **first** two `"` on the
   line) that splits on whitespace into exactly three parts: method, target, protocol.
2. Its **last** whitespace-separated field is the request time in seconds: digits, a dot
   and exactly three digits, such as `0.120` or `1.005`.

Every other line, blank ones included, is **skipped** and counted. Nothing in a skipped
line contributes to any endpoint. The user agent can contain spaces; the request never
contains a `"`.

- An **endpoint** is the method plus the target's path: the target up to, not including,
  the first `?`. `GET /a?x=1` and `GET /a` are the same endpoint; `GET /a` and `POST /a`
  are not.
- Latency is in **whole milliseconds**, converted exactly: `1.005` is 1005 ms.
- **Percentiles use the nearest-rank method.** With the endpoint's `n` latencies sorted
  ascending, the p-th percentile is the value at 1-based rank `ceil(p * n / 100)`. Compute
  the rank with integers. Floating point gets this wrong.

## Output

One line per endpoint:

```
<method> <path> n=<count> p50=<ms> p95=<ms> p99=<ms> max=<ms>
```

sorted by p99 descending, then `n` descending, then `<method> <path>` in ascending byte
order (plain string comparison: `/A` before `/a`). Then always one final line:

```
endpoints <E> requests <R> skipped <S>
```

`R` is the number of valid lines. Nothing else on stdout. Exit 0.

## Worked example

Input:

```
10.0.0.5 - - [24/Nov/2026:10:00:01 +0000] "GET /api/v1/users?id=7 HTTP/1.1" 200 512 "-" "curl/8.5.0" 0.120
10.0.0.6 - - [24/Nov/2026:10:00:01 +0000] "GET /api/v1/users HTTP/1.1" 200 498 "-" "Mozilla/5.0 (X11; Linux x86_64)" 0.030
10.0.0.5 - - [24/Nov/2026:10:00:02 +0000] "POST /api/v1/orders HTTP/1.1" 201 77 "-" "curl/8.5.0" 1.005
10.0.0.7 - - [24/Nov/2026:10:00:02 +0000] "GET /api/v1/users HTTP/1.1" 499 0 "-" "curl/8.5.0" -
10.0.0.8 - - [24/Nov/2026:10:00:03 +0000] "GET /api/v1/users HTTP/1.1" 200 501 "-" "kube-probe/1.31" 0.045
10.0.0.9 - - [24/Nov/2026:10:00:03 +0000] "-" 400 0 "-" "-" 0.000
```

Output:

```
POST /api/v1/orders n=1 p50=1005 p95=1005 p99=1005 max=1005
GET /api/v1/users n=3 p50=45 p95=120 p99=120 max=120
endpoints 2 requests 4 skipped 2
```

The client that gave up (`499`, request time `-`) and the bad request line (`"-"`) are
skipped. `GET /api/v1/users` has 30, 45 and 120 ms: p50 is rank `ceil(1.5) = 2`, so 45.

## Setup

```bash
./setup.sh      # writes a practice log to sample/access.log
python3 solve.py < sample/access.log
```

## Grading

```bash
./verify.sh
```

Runs your program against hidden cases (an empty log, junk lines, rank and rounding edge
cases, a 400k-line log with a 10-second limit) and compares the output exactly. Each case's
input and your output are left in `.verify-last/<case>/`.

Keep notes in `MY-NOTES.md`. Be ready to say out loud why p99 matters more than the mean,
and what you would do differently if the log were 50 GB.

## Rules

- **No AI assistance.**
- Restate the problem and name your data structure before you type.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
