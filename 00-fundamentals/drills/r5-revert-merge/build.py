"""Builds notifier and its protected origin for r5-revert-merge. Deterministic."""
import os
import sys

sys.path.insert(0, sys.argv[2])
from gitrepo import Repo  # noqa: E402

work = sys.argv[1]
MEI, SAM, LEO, PRIYA = ("Mei Chen <mei.chen@example.com>", "Sam Ortiz <sam.ortiz@example.com>",
                        "Leo Brandt <leo.brandt@example.com>", "Priya Nair <priya.nair@example.com>")
origin = Repo(os.path.join(work, "origin.git"), bare=True)
origin.git("config", "receive.denyNonFastForwards", "true")
origin.git("config", "receive.denyDeletes", "true")
r = Repo(os.path.join(work, "notifier"), start="2026-11-02 09:00")
r.git("remote", "add", "origin", origin.path)

r.write("notifier/__init__.py", "")
r.write("notifier/sender.py", '''import smtplib


def send(to, subject, body, smtp=None):
    smtp = smtp or smtplib.SMTP("localhost")
    smtp.sendmail("noreply@example.com", [to], "Subject: %s\\n\\n%s" % (subject, body))
    return 1
''')
r.write("templates/welcome.txt", "Welcom to the service, {name}!\n")
r.write("CHANGELOG.md", "# Changelog\n\n## 2.3.0\n- first release on the new mail relay\n")
r.commit("Initial notifier", author=MEI)
for i in range(1, 12):
    r.tick(hours=20)
    r.append("CHANGELOG.md" if i % 3 else "notifier/__init__.py",
             "- housekeeping %d\n" % i if i % 3 else "# rev %d\n" % i)
    r.commit("chore: housekeeping %d" % i, author=[MEI, SAM, LEO][i % 3])
r.git("push", "-q", "-u", "origin", "main")

r.git("checkout", "-q", "-b", "feature/batch-send")
r.tick(hours=3)
r.write("notifier/batch.py", '''from .sender import send


def send_batch(recipients, subject, body, smtp=None, size=50):
    sent = 0
    for i in range(0, len(recipients), size):
        for to in recipients[i:i + size]:
            sent += send(to, subject, body, smtp=smtp)
    return sent
''')
r.commit("batch: send in groups of 50", author=SAM)
r.replace("notifier/sender.py", "    return 1\n", "    smtp.quit()\n    return 1\n")
r.commit("sender: close the connection after each send", author=SAM)
r.write("tests/test_batch.py", "from notifier.batch import send_batch\n")
r.commit("batch: tests", author=SAM)
r.git("checkout", "-q", "main")
r.tick(hours=2)
r.merge("feature/batch-send", "Merge pull request #212 from feature/batch-send\n\nBatch sending for the weekly digest.", author=MEI)
r.git("branch", "-q", "-d", "feature/batch-send")
r.tick(hours=1)
r.replace("templates/welcome.txt", "Welcom ", "Welcome ")
r.commit("templates: fix typo in welcome email", author=PRIYA)
r.append("CHANGELOG.md", "\n## 2.4.0\n- batch sending\n- welcome email typo\n")
r.commit("changelog: 2.4.0", author=LEO)
r.git("push", "-q", "origin", "main")
