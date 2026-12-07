# f01 challenge: `logsum.sh`, a log summary with a contract

**Type:** build to a contract. **Time:** 45-90 minutes.

The on-call team wants a small script that summarises access logs and doubles as a health
check: a cron job and a monitoring agent will both call it and act on its exit code. Other
programs will parse its output, so the output format and the exit codes are a contract.

Write it as **`challenge/work/logsum.sh`** (create `work/` yourself; it is git-ignored).
Bash is the intended language, but anything that meets the contract passes.

## Input

Log files, one request per line, fields separated by single spaces:

```
2026-03-01T10:00:00Z GET /api/users 200 120
<timestamp>          <method> <path> <status> <duration_ms>
```

- A **valid line** has exactly five fields, a status of three digits from 100 to 599, and a
  duration that is a non-negative integer (milliseconds).
- **Blank lines** and lines whose first character is `#` are ignored silently.
- Any other line is **malformed**: skip it, and write one line to **stderr** for each, which
  must contain `<file>:<line number>` (the file name exactly as given on the command line,
  `-` for stdin; line numbers start at 1). Malformed lines never change the exit code.

## Usage

```
logsum.sh [-t MS] [FILE...]
```

- With no `FILE`, or a `FILE` of `-`, read stdin.
- With several files, summarise them all together, in order.
- `-t MS` (a non-negative integer) adds the `slow=` line below.

## Output (stdout), exactly these lines in this order

```
requests=<valid lines>
2xx=<count>
3xx=<count>
4xx=<count>
5xx=<count>
slowest=<path> <duration_ms>
slow=<count of requests with duration >= MS>      (only with -t)
```

- `1xx` responses count toward `requests` but have no line of their own.
- `slowest` is the request with the largest duration; on a tie, the one that came first. With
  no valid requests it is `slowest=-`.
- Nothing else goes to stdout.

## Exit codes

| Code | When |
|---|---|
| 0 | summary printed, no 5xx responses |
| 3 | summary printed, at least one 5xx response (unhealthy) |
| 2 | usage or input error: unknown option, bad or missing `-t` value, a file that doesn't exist or can't be read. Write a message to stderr and **nothing to stdout**, even if other files were fine. |

## Signals

When the process group running `logsum.sh` receives `SIGTERM` (as it would from a service
manager or Ctrl-C style job control), the script must exit within 3 seconds with status
**143**, leave **no processes** behind, and leave **no temp files** behind in `$TMPDIR`.

## Performance

20,000 lines must summarise in under 15 seconds.

## Done when

```bash
./verify.sh      # exit 0 = PASS
```

`verify.sh` generates its own fixture logs, runs your script with many argument combinations
and checks stdout, stderr and exit codes. It prints the first thing that's wrong.

## Rules

- No AI assistance. `man bash`, `man awk`, `help trap` and the tutorial are your references.
- Don't edit `verify.sh`.
- Fill in `MY-NOTES.md`: in particular, how you made the signal requirement hold and why.
