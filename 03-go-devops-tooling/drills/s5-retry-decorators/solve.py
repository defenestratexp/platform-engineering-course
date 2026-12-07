#!/usr/bin/env python3
"""Three decorators for the deploy tooling: count_calls, retry, memoize.

Write the three decorators below to the contract in README.md. The bottom of
this file hands them to the given driver (driver.py), which runs the hidden
scenarios from stdin. Don't edit driver.py or the last two lines.

Usage: python3 solve.py < scenarios.txt
"""
import functools  # noqa: F401  (you'll want it)
import time

raise SystemExit("not written yet")  # DRILL-STUB: delete this line when you start


def count_calls(func):
    raise NotImplementedError


def retry(attempts, exceptions=(Exception,), base_delay=1.0, sleep=time.sleep):
    raise NotImplementedError


def memoize(func):
    raise NotImplementedError


if __name__ == "__main__":
    import sys
    sys.dont_write_bytecode = True
    import driver
    driver.run(globals())
