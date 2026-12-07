#!/usr/bin/env python3
"""A per-key token-bucket rate limiter for the internal API gateway.

Write RateLimiter below to the contract in README.md. The bottom of this file
hands it to the given driver (driver.py), which runs the hidden scenarios from
stdin. Don't edit driver.py or the last lines of this file.

Usage: python3 solve.py < scenarios.txt
"""
import time

raise SystemExit("not written yet")  # DRILL-STUB: delete this line when you start


class RateLimiter:
    def __init__(self, rate, burst, clock=time.monotonic):
        raise NotImplementedError

    def allow(self, key, cost=1):
        raise NotImplementedError

    def remaining(self, key):
        raise NotImplementedError


if __name__ == "__main__":
    import sys
    sys.dont_write_bytecode = True
    import driver
    driver.run(globals())
