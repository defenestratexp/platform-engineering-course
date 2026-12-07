# Scripting: one noisy client takes the gateway down

**Budget:** ~20m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the incident review, 10:15:

> One batch job retried in a tight loop and starved every other caller of the internal
> gateway for twenty minutes. We need a per-client rate limiter: steady rate, small bursts
> allowed, one client can't spend another's budget. Write it as a class with a clock we
> can inject, so the tests don't have to sleep.

Write the class `RateLimiter` in `solve.py` (Python 3, standard library only). The bottom
of `solve.py` hands it to the given `driver.py`, which runs the hidden scenarios. Don't
edit `driver.py` or the last lines of `solve.py`.

## The contract: a token bucket per key

### `RateLimiter(rate, burst, clock=time.monotonic)`

- `rate`: tokens added per second, a number `> 0` (may be fractional, such as `0.25`).
- `burst`: the bucket's capacity, an int `>= 1`.
- `clock`: a zero-argument function returning the current time in seconds. Always call
  it for the time; never call `time` directly. The driver passes a fake clock.
- If `rate <= 0` or `burst < 1`, raise `ValueError` from the constructor.

### `allow(key, cost=1) -> bool`

- `key` is any string (a client IP, a service name). Every key has its own bucket.
- A key seen for the first time starts with a **full** bucket: `burst` tokens.
- Before deciding, refill the bucket: add `rate * (seconds since this key's bucket was
  last refilled)`, and cap it at `burst`. Tokens are fractional; keep the fraction.
- If the bucket holds at least `cost` tokens, subtract `cost` and return `True`.
  Otherwise return `False` and **spend nothing**.
- `cost < 1` raises `ValueError`. A `cost` above `burst` can never succeed; return `False`.
- Return a real `bool`.

### `remaining(key) -> int`

- Refill as above, then return the number of **whole** tokens in the key's bucket, rounded
  down. It never spends anything. An unseen key reports `burst`.

The clock never goes backwards. Calls in the same instant see no refill.

## What the driver does

`python3 solve.py < scenarios.txt`. One command per line, one output line per command:

| Command | What it does | Prints |
| --- | --- | --- |
| `new <rate> <burst>` | a fresh `RateLimiter` on a fake clock at `t=0` | `new rate=2 burst=3` |
| `t <seconds>` | moves the fake clock | `t=0.5` |
| `allow <key> [<cost>]` | calls `allow` | `allow alice -> yes` |
| `remaining <key>` | calls `remaining` | `remaining alice -> 0` |
| `bad <rate> <burst>` | constructs one, expecting `ValueError` | `bad 0 5 -> ValueError` |
| `badcost <key> <cost>` | calls `allow`, expecting `ValueError` | `badcost k 0 -> ValueError` |

## Worked example

```
new 2 3                          new rate=2 burst=3
allow alice                      allow alice -> yes
allow alice                      allow alice -> yes
allow alice                      allow alice -> yes
allow alice                      allow alice -> no
remaining alice                  remaining alice -> 0
t 0.5                            t=0.5
allow alice                      allow alice -> yes
allow alice                      allow alice -> no
t 10                             t=10
remaining alice                  remaining alice -> 3
allow bob 3                      allow bob 3 -> yes
allow bob                        allow bob -> no
```

Half a second at 2 tokens/s is one token. Ten seconds would be twenty, but the bucket
caps at 3. `bob` is a different key, so `alice` spending everything costs him nothing.

## Setup

```bash
./setup.sh      # writes the practice scenarios to sample/scenarios.txt
python3 solve.py < sample/scenarios.txt
```

## Grading

```bash
./verify.sh
```

Runs the driver against hidden scenarios (burst, partial refill, fractional rates,
weighted costs, validation, 2,000 random commands) and compares the output exactly. Each
case's input and your output are left in `.verify-last/<case>/`.

Keep notes in `MY-NOTES.md`. Be ready to say out loud: token bucket vs fixed window vs
sliding window, what happens to memory with a million distinct keys, and what changes when
the gateway runs as six replicas instead of one.

## Rules

- **No AI assistance.**
- Restate the problem and name your data structure before you type.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
