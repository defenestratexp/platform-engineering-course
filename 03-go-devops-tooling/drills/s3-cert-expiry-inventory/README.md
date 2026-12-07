# Scripting: what expires before the change freeze

**Budget:** ~25m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the security team, ahead of the holiday change freeze:

> We had an outage last year because an intermediate in a chain bundle expired and
> nobody was watching it, only the leaf. We've dumped every certificate we could find
> (ingress secrets, Kafka keystores, a few things off Windows boxes) into one directory
> tree. We need a report of everything that has expired or will expire within N days,
> soonest first, including certificates buried in bundles. The dump is messy: keys mixed
> in with certs, a couple of DER files, some files that aren't certificates at all.

This is a timed coding exercise in the style of a HackerRank screen. Write it in
`solve.py` (Python 3; the standard library plus `cryptography`, or shell out to
`openssl`). If you would rather use Bash and `openssl`, delete `solve.py` and write
`solve.sh`; `verify.sh` uses `solve.sh` when it exists.

## Input

Your program is run as:

```
python3 solve.py DIR DAYS NOW
```

- `DIR`: a directory. Examine **every regular file** under it, recursively, whatever its
  name or extension.
- `DAYS`: an integer, `DAYS >= 0`.
- `NOW`: the reference time, always in the form `YYYY-MM-DDTHH:MM:SSZ` (UTC). Use it, not
  the system clock.

## Rules

- A **certificate block** is everything from a line `-----BEGIN CERTIFICATE-----` to the
  next line `-----END CERTIFICATE-----`. Files may use `\n` or `\r\n` line endings, may
  hold several blocks, and may hold other PEM blocks (keys, for example), which are not
  certificate blocks. Files with no certificate blocks, including binary files, contribute
  nothing.
- Number the certificate blocks in each file `1, 2, 3, ...` in the order they appear.
  A block that does not parse as an X.509 certificate is skipped, but **still uses up its
  number**.
- A certificate is **reported** if its notAfter is at or before `NOW + DAYS days`. That
  includes certificates that have already expired.
- `days_left` = (notAfter - NOW) in seconds, divided by 86400, **rounded down** (towards
  negative infinity). Half a day left is `0`; expired half a day ago is `-1`.

## Output

One line per reported certificate:

```
<notAfter> <days_left> <path>:<n> <CN>
```

- `<notAfter>` in the form `YYYY-MM-DDTHH:MM:SSZ`.
- `<path>` is the file's path relative to `DIR`, with `/` separators, and `<n>` is the
  block number from the rules above.
- `<CN>` is the subject's first commonName, or `-` if the subject has none. It may contain
  spaces.

Sort by notAfter ascending, then path in ascending byte order, then `n` ascending.

Then always one final line: `scanned <s> reported <r>`, where `s` is the number of
certificate blocks that parsed successfully and `r` the number of lines printed above it.

Nothing else on stdout. Exit 0.

## Worked example

```
certs/
  web/api.pem         one certificate:   CN=api.shop.internal, notAfter 2026-11-20T08:00:00Z
  web/fullchain.pem   three certificates: CN=www.shop.example   2026-11-12T00:00:00Z
                                          CN=Example Issuing CA 2029-01-01T00:00:00Z
                                          CN=Example Root CA    2035-01-01T00:00:00Z
  old/legacy.pem      one certificate, subject has no CN, notAfter 2026-11-01T18:30:00Z
  notes.txt           not a certificate
```

`python3 solve.py certs 30 2026-11-05T12:00:00Z` prints:

```
2026-11-01T18:30:00Z -4 old/legacy.pem:1 -
2026-11-12T00:00:00Z 6 web/fullchain.pem:1 www.shop.example
2026-11-20T08:00:00Z 14 web/api.pem:1 api.shop.internal
scanned 5 reported 3
```

`legacy.pem` expired 3 days 17.5 hours before `NOW`, which rounds down to `-4`. The
issuing and root CAs in the bundle are outside the 30-day window but were scanned.

## Setup

```bash
./setup.sh      # writes a practice directory to sample/certs/
python3 solve.py sample/certs 30 2026-11-05T12:00:00Z
```

Handy for building your own test certificates:

```bash
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null \
    -subj "/CN=test.example" -days 10 -out test.pem
openssl x509 -in test.pem -noout -subject -enddate
```

## Grading

```bash
./verify.sh
```

Runs your program against hidden directories (including an empty one, exact window
boundaries, ties, bundles, broken blocks and binary files) and compares the output
exactly. Each case's directory and your output are left in `.verify-last/<case>/` so you
can debug a failure. Exit 2 means `solve.py` is still the stub.

Keep notes in `MY-NOTES.md` as you go: how you approached it, what you tested, what
you'd change with more time. In the interview, narrating that is half the score.

## Rules of the drill

- **No AI assistance.**
- Talk through your approach out loud before you type, the way you would on a screen.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
