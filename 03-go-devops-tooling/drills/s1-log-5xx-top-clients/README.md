# Scripting: which clients are eating the 5xx budget

**Budget:** ~20m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the on-call handoff, 07:30:

> The edge error rate spiked overnight and I'd like to know whether it's everyone or a
> handful of clients. Can you give me something I can pipe the nginx access log into
> that tells me the top N client IPs by number of 5xx responses? The log has some junk
> lines in it from a logrotate accident, so it can't fall over on those.

This is a timed coding exercise in the style of a HackerRank screen. Write it in
`solve.py` (Python 3, standard library only). If you would rather use Bash, delete
`solve.py` and write `solve.sh`; `verify.sh` uses `solve.sh` when it exists.

## Input

Your program is run as `python3 solve.py N` (or `bash solve.sh N`), with the log on
**stdin**. `N` is an integer, `N >= 0`.

Each line is meant to be one request in nginx's `combined` format:

```
<ip> <ident> <user> [<timestamp>] "<request>" <status> <bytes>[ <anything else>]
```

A line is **valid** only if all of these hold:

1. `<ip>` is an IPv4 address: exactly four decimal numbers separated by dots, each 0-255.
2. `<ident>` and `<user>` are each one or more non-space characters.
3. `<timestamp>` is enclosed in `[` `]` and contains no `]`.
4. `<request>` is enclosed in double quotes and contains no double quote. It may contain
   spaces and may be empty.
5. `<status>` is exactly three digits, with a value from 100 to 599 inclusive.
6. `<bytes>` is one or more digits, or a single `-`.
7. The fields above are separated by **exactly one space**. After `<bytes>` the line
   either ends, or continues with a space followed by anything at all (referrer, user
   agent, ...), which you ignore.

Every other line, including blank lines, is **malformed**: skip it and count it.

## Output

A 5xx is a valid line with status 500-599. Print, to stdout:

1. Up to `N` lines of `<ip> <count>`: the client IPs with the most 5xx responses, most
   first. Ties are broken by IP address in **numeric** order, lowest first (compare the
   four octets as numbers, left to right). IPs with no 5xx responses never appear. If
   fewer than `N` IPs had a 5xx, print them all.
2. Then always one final line: `skipped <k>`, where `k` is the number of malformed lines.

Nothing else on stdout. Exit 0.

## Worked example

Input (`N=2`):

```
10.0.0.10 - - [05/Nov/2026:10:00:01 +0000] "GET /api/cart HTTP/1.1" 503 512 "-" "curl/8.4.0"
10.0.0.9 - - [05/Nov/2026:10:00:02 +0000] "POST /api/checkout HTTP/1.1" 500 0 "-" "Go-http-client/1.1"
10.0.0.10 - frank [05/Nov/2026:10:00:03 +0000] "GET / HTTP/1.1" 200 2048
172.16.4.2 - - [05/Nov/2026:10:00:04 +0000] "GET /health HTTP/1.1" 502 - "-" "kube-probe/1.35"
10.0.0.9 - - [05/Nov/2026:10:00:05 +0000] "GET /api/cart HTTP/1.1" 504 0 "-" "curl/8.4.0"
10.0.0.10 - - [05/Nov/2026:10:00:06 +0000] "GET /api/cart HTTP/1.1" 502 0 "-" "curl/8.4.0"
10.0.0.9 - - [05/Nov/2026:10:00:07 +0000] "GET /login HTTP/1.1" 404 153 "-" "curl/8.4.0"
api.internal - - [05/Nov/2026:10:00:08 +0000] "GET / HTTP/1.1" 500 12 "-" "curl/8.4.0"
192.168.1.20 - - [05/Nov/2026:10:00:09 +0000] "GET / HTTP/1.1"
192.168.1.20 - - [05/Nov/2026:10:00:10 +0000] "GET / HTTP/1.1" 500 0
```

Output:

```
10.0.0.9 2
10.0.0.10 2
skipped 2
```

`10.0.0.9` and `10.0.0.10` both have two 5xx; `9 < 10`, so `10.0.0.9` comes first. The
`api.internal` line and the line with no status are malformed. With `N=5` the output
would continue with `172.16.4.2 1` and `192.168.1.20 1` before the `skipped` line.

## Setup

```bash
./setup.sh      # writes a larger practice log to sample/access.log
python3 solve.py 5 < sample/access.log
```

## Grading

```bash
./verify.sh
```

Runs your program against hidden test cases (including empty input, ties, and a large
log) and compares the output exactly. Each case's input and your output are left in
`.verify-last/<case>/` so you can debug a failure. Exit 2 means `solve.py` is still
the stub.

Keep notes in `MY-NOTES.md` as you go: how you approached it, what you tested, what
you'd change with more time. In the interview, narrating that is half the score.

## Rules

- **No AI assistance.**
- Talk through your approach out loud before you type, the way you would on a screen.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
