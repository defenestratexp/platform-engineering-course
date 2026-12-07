"""Builds the rate-limiter repo for r6-rebase-conflict. Deterministic."""
import sys

sys.path.insert(0, sys.argv[2])
from gitrepo import Repo  # noqa: E402

LEO, YOU, MEI = ("Leo Brandt <leo.brandt@example.com>", "You <you@example.com>",
                 "Mei Chen <mei.chen@example.com>")
r = Repo(sys.argv[1], start="2026-11-09 09:00")
r.write("limiter/__init__.py", "")
r.write("limiter/backoff.py", '''"""Retry delays for the outbound HTTP client."""


def backoff(attempt, base=0.1):
    """Delay in seconds before retry number `attempt` (0-based)."""
    return base * (2 ** attempt)
''')
r.write("tests/__init__.py", "")
r.write("tests/test_backoff.py", '''import unittest

from limiter.backoff import backoff


class BackoffTest(unittest.TestCase):
    def test_doubles(self):
        self.assertAlmostEqual(backoff(0), 0.1)
        self.assertAlmostEqual(backoff(3), 0.8)
''')
r.write("README.md", "# rate-limiter\n\nRetry and backoff helpers.\n\n## Usage\n\n    backoff(attempt)\n")
r.commit("Initial rate-limiter", author=MEI)
r.tick(hours=4)
r.append("README.md", "\nRun the tests with `python3 -m unittest`.\n")
r.commit("readme: how to run the tests", author=MEI)
base = r.head()

# Your branch: jitter.
r.git("checkout", "-q", "-b", "feature/jitter")
r.tick(hours=20)
r.write("limiter/backoff.py", '''"""Retry delays for the outbound HTTP client."""
import random


def backoff(attempt, base=0.1, jitter=0.0, rng=random.random):
    """Delay in seconds before retry number `attempt` (0-based).

    jitter adds up to that fraction of the delay at random, so clients that failed
    together don't all retry together.
    """
    delay = base * (2 ** attempt)
    return delay + delay * jitter * rng()
''')
r.commit("backoff: optional jitter", author=YOU)
r.append("tests/test_backoff.py", '''
    def test_jitter(self):
        self.assertAlmostEqual(backoff(1, jitter=0.5, rng=lambda: 1.0), 0.3)
        self.assertAlmostEqual(backoff(1, jitter=0.5, rng=lambda: 0.0), 0.2)
''')
r.commit("backoff: test jitter", author=YOU)
r.replace("README.md", "    backoff(attempt)\n", "    backoff(attempt, jitter=0.2)\n")
r.commit("readme: document jitter", author=YOU)

# Meanwhile on main: a cap.
r.git("checkout", "-q", "main")
r.tick(hours=2)
r.write("limiter/backoff.py", '''"""Retry delays for the outbound HTTP client."""


def backoff(attempt, base=0.1, max_delay=5.0):
    """Delay in seconds before retry number `attempt` (0-based), never above max_delay."""
    return min(base * (2 ** attempt), max_delay)
''')
r.commit("backoff: cap the delay at max_delay (INC-7031: 13-minute retries)", author=LEO)
r.append("tests/test_backoff.py", '''
    def test_cap(self):
        self.assertAlmostEqual(backoff(10), 5.0)
        self.assertAlmostEqual(backoff(10, max_delay=2.0), 2.0)
''')
r.commit("backoff: test the cap", author=LEO)
r.tick(hours=1)
r.replace("README.md", "    backoff(attempt)\n", "    backoff(attempt, max_delay=5.0)\n")
r.commit("readme: document max_delay", author=LEO)
r.git("checkout", "-q", "feature/jitter")
