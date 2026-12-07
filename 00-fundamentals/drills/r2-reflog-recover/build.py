"""Builds the ledger-api repo and its origin for r2-reflog-recover. Deterministic."""
import os
import sys

sys.path.insert(0, sys.argv[2])
from gitrepo import Repo  # noqa: E402

work = sys.argv[1]
ME = "You <you@example.com>"
DEVS = ["Mei Chen <mei.chen@example.com>", "Sam Ortiz <sam.ortiz@example.com>"]
origin = Repo(os.path.join(work, "origin.git"), bare=True)
r = Repo(os.path.join(work, "ledger-api"), start="2026-11-02 09:00")
r.git("remote", "add", "origin", origin.path)

r.write("README.md", "# ledger-api\n\nThe ledger HTTP API.\n")
r.write("app/__init__.py", "")
r.write("app/server.py", "ROUTES = {}\n\n\ndef route(path):\n    def wrap(fn):\n        ROUTES[path] = fn\n        return fn\n    return wrap\n")
r.write("app/auth.py", "def check_token(token):\n    return token is not None\n")
r.write("docs/runbook.md", "# Runbook\n\n## Restarting\n\nkubectl rollout restart deploy/ledger-api\n")
r.commit("Initial ledger-api", author=DEVS[0])
for i, (path, line) in enumerate([
        ("app/server.py", "\n\n@route('/health')\ndef health():\n    return 'ok'\n"),
        ("app/server.py", "\n\n@route('/balances')\ndef balances():\n    return []\n"),
        ("docs/runbook.md", "\n## Health\n\ncurl /health\n"),
        ("app/server.py", "\n\n@route('/entries')\ndef entries():\n    return []\n"),
        ("README.md", "\nOwned by the ledger team.\n")]):
    r.tick(hours=20)
    r.append(path, line)
    r.commit("ledger: change %d to %s" % (i + 1, path.split('/')[-1]), author=DEVS[i % 2])
r.git("push", "-q", "-u", "origin", "main")

# Three local commits that never got pushed.
r.tick(hours=20)
r.append("app/auth.py", "\n\ndef refresh(token):\n    return token + '.refreshed'\n")
r.commit("auth: add token refresh", author=ME)
r.append("app/auth.py", "\n\ndef with_retry(call, token):\n    try:\n        return call(token)\n    except PermissionError:\n        return call(refresh(token))\n")
r.commit("auth: retry once on 401 with a refreshed token", author=ME)
r.write("tests/test_auth.py", "from app.auth import refresh\n\n\ndef test_refresh():\n    assert refresh('t') == 't.refreshed'\n")
r.commit("auth: tests for refresh", author=ME)

# A teammate pushes; you "sync" the wrong way.
r.tick(hours=1)
r.git("checkout", "-q", "-b", "tmp-mei", "origin/main")
r.append("app/server.py", "\n\n@route('/version')\ndef version():\n    return '2.4.0'\n")
r.commit("server: add /version", author=DEVS[0])
r.git("push", "-q", "origin", "tmp-mei:main")
r.git("checkout", "-q", "main")
r.git("branch", "-q", "-D", "tmp-mei")
r.tick(minutes=10)
r.git("fetch", "-q", "origin")
r.git("reset", "-q", "--hard", "origin/main")

# Life goes on.
r.tick(minutes=30)
r.append("docs/runbook.md", "\n## Token refresh\n\nTokens are refreshed by the client.\n")
r.commit("docs: runbook note on token refresh", author=ME)
r.git("checkout", "-q", "-b", "spike/cache")
r.append("app/server.py", "\nCACHE = {}\n")
r.commit("spike: try an in-process cache", author=ME)
r.git("checkout", "-q", "main")
r.git("branch", "-q", "-D", "spike/cache")
r.git("checkout", "-q", "HEAD~1")
r.git("checkout", "-q", "main")
