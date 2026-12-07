# Scripting: decorators for the deploy tooling

**Budget:** ~35m  ·  **Needs:** Python 3
**Module:** [03 Go for DevOps tooling](../../README.md)  ·  **Lesson:** [f01](../../../00-fundamentals/f01-shell-linux/)

## The ask

From the tooling channel, 14:05:

> The deploy scripts call a config endpoint that drops about one request in five, and
> half the team has pasted their own `for i in range(3): try:` loop around it. I want one
> `@retry` everyone uses, a `@count_calls` so we can see how often we actually hit the
> endpoint, and a `@memoize` for the lookups that never change during a run. And whatever
> you do, don't break `--help`: it prints each command's name and docstring.

Write three decorators in `solve.py` (Python 3, standard library only). The bottom of
`solve.py` passes them to the given `driver.py`, which runs the hidden scenarios. Don't
edit `driver.py` or the last lines of `solve.py`.

## The contract

Every decorated function must keep the original function's `__name__` and `__doc__`,
including when decorators are stacked.

### `count_calls(func)`

- Returns a wrapper with an integer attribute `calls`, starting at `0`.
- Every call to the wrapper adds 1, whether `func` returns or raises.
- Return values and exceptions pass through unchanged.

### `retry(attempts, exceptions=(Exception,), base_delay=1.0, sleep=time.sleep)`

A decorator **factory**: `@retry(3)` or `@retry(5, exceptions=(TimeoutError,))`.

- `attempts` is the total number of calls allowed, first try included. If it is less than
  `1`, raise `ValueError` as soon as `retry(...)` is called, before anything is decorated.
- Call `func`. If it returns, return its value.
- If it raises an exception that is an instance of one of `exceptions` and there are
  attempts left, call `sleep(delay)` and try again. The delay before retry `k` (k = 1, 2,
  ...) is `base_delay * 2 ** (k - 1)`: with the default, 1, 2, 4, ...
- Never sleep after the last attempt. When the last attempt fails, re-raise **that**
  exception object unchanged.
- An exception that is not in `exceptions` propagates at once: no retry, no sleep.
- Use the `sleep` argument, never `time.sleep` directly. The driver passes a recorder so
  the tests run instantly.
- Arguments (positional and keyword) are passed through on every attempt.

### `memoize(func)`

- Caches return values by the call's arguments. Same positional arguments and same
  keyword arguments means a cache hit, whatever order the keywords were given in.
  `f(1, 2)` and `f(2, 1)` are different calls.
- If any argument can't be used as a cache key (a list, say), call `func` every time and
  don't crash.
- A call that raises is not cached.

## What the driver does

`python3 solve.py < scenarios.txt`. One command per line, one output line per command:

| Command | What it exercises |
| --- | --- |
| `flaky F A KIND` | A function that fails its first `F` calls with `TransientError` (KIND `transient`) or `FatalError` (KIND `fatal`), then returns. Wrapped as `retry(A, exceptions=(TransientError,), base_delay=0.5)` around `count_calls`. Prints the result or the exception raised, how many times the function really ran, and the sleeps. |
| `multi` | `retry` with two exception types, keyword arguments and `base_delay=0.25`. |
| `retry-bad A` | Whether `retry(A)` raises `ValueError`. |
| `memo ARGS` | One memoized function shared for the whole run. Tokens are ints, `(1,2)` tuples, `[1,2]` lists, `k=v` keywords, or `boom` (makes it raise). Prints the result and how many times the real function has run so far. |
| `names` | `__name__` / docstring / result of a function under each decorator, and all three stacked. |

## Worked example

```
$ printf 'flaky 2 3 transient\nflaky 3 3 transient\nmemo 1 2\nmemo 1 2\n' | python3 solve.py
flaky fails=2 attempts=3 kind=transient -> ok config-v42 calls=3 sleeps=0.5,1.0
flaky fails=3 attempts=3 kind=transient -> raised TransientError(attempt 3) calls=3 sleeps=0.5,1.0
memo 1 2 -> 3 underlying_calls=1
memo 1 2 -> 3 underlying_calls=1
```

## Setup

```bash
./setup.sh      # writes practice scenarios to sample/scenarios.txt
python3 solve.py < sample/scenarios.txt
```

## Grading

```bash
./verify.sh
```

Runs the driver against hidden scenarios and compares the output exactly. Each case's
input and your output are left in `.verify-last/<case>/`.

Keep notes in `MY-NOTES.md`. Be ready to say out loud what a decorator is, what
`@retry(3)` evaluates to before it touches the function, and what goes wrong without
`functools.wraps`.

## Rules

- **No AI assistance.**
- Talk through your approach before you type.

## Done when

`verify.sh` prints PASS, inside the budget.

## Cleanup

```bash
./teardown.sh
```
