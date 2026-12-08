#!/usr/bin/env bash
# l01 verify: grades work/answers.yaml against questions.yaml.
# Each answer is normalised and compared with a salted hash in answers.sha, so the key is
# not in this repo. Prints a score per topic, weakest first, with the lessons to revisit.
# PASS needs 80% overall and at least 60% in every topic.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (pip install pyyaml, or apt install python3-yaml)."

F="$DRILL_DIR/work/answers.yaml"
[ -f "$F" ] || fail "work/answers.yaml is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR" "$F" <<'PY'
import hashlib, os, sys, yaml
DIR, F = sys.argv[1], sys.argv[2]
SALT = "m17-l01-oral"
OVERALL, PER_TOPIC = 0.80, 0.60
bank = yaml.safe_load(open(os.path.join(DIR, "questions.yaml")))
key = dict(l.split() for l in open(os.path.join(DIR, "answers.sha")) if l.strip())
try:
    A = yaml.safe_load(open(F)) or {}
    assert isinstance(A, dict)
except Exception as e:
    print(f"work/answers.yaml is not a YAML mapping of question id to answer: {e}", file=sys.stderr)
    sys.exit(1)

problems = []
def norm(q, v):
    t, opts = q["type"], set(q.get("options", {}))
    if v is None or v == "" or v == []:
        return None
    if t in ("multi", "order"):
        if not isinstance(v, list):
            problems.append(f"{q['id']}: answer with a list of letters, e.g. [a, c]"); return None
        xs = [str(x).strip().lower() for x in v]
        if not set(xs) <= opts:
            problems.append(f"{q['id']}: {v} uses letters that are not options"); return None
        if t == "order":
            if sorted(xs) != sorted(opts):
                problems.append(f"{q['id']}: an ordering must list every option exactly once"); return None
            return ",".join(xs)
        return ",".join(sorted(set(xs)))
    if isinstance(v, (list, dict)):
        problems.append(f"{q['id']}: answer with a single value"); return None
    s = str(v).strip().lower()
    if t == "choice":
        if s not in opts:
            problems.append(f"{q['id']}: {v!r} is not one of the options"); return None
        return s
    try:
        s = f"{float(s):g}"
    except ValueError:
        pass
    return s

topics = bank["topics"]
score = {t: [0, 0] for t in topics}
unanswered = 0
unknown = set(A) - {q["id"] for q in bank["questions"]}
for q in bank["questions"]:
    score[q["topic"]][1] += 1
    n = norm(q, A.get(q["id"]))
    if n is None:
        unanswered += 1; continue
    if hashlib.sha256(f"{SALT}|{q['id']}|{n}".encode()).hexdigest() == key[q["id"]]:
        score[q["topic"]][0] += 1

right = sum(r for r, _ in score.values())
total = sum(n for _, n in score.values())
print(f"  score: {right}/{total} ({100*right/total:.0f}%), {unanswered} unanswered")
print("  by topic, weakest first:")
order = sorted(topics, key=lambda t: (score[t][0] / score[t][1], t))
for t in order:
    r, n = score[t]
    print(f"    {100*r/n:4.0f}%  {r:2d}/{n:<2d}  {t:13s} {topics[t]['title']}")
weak = [t for t in order if score[t][0] < score[t][1]][:3]
if weak:
    print("  revisit:")
    for t in weak:
        print(f"    {t}: " + ", ".join(f"{p}/" for p in topics[t]["review"]))
for p in problems:
    print(f"  ! {p}", file=sys.stderr)
for u in sorted(unknown):
    print(f"  ! {u}: not a question id (ignored)", file=sys.stderr)
low = [t for t in topics if score[t][0] / score[t][1] < PER_TOPIC]
if right / total < OVERALL or low:
    why = []
    if right / total < OVERALL: why.append(f"overall {100*right/total:.0f}% is below {100*OVERALL:.0f}%")
    if low: why.append(f"below {100*PER_TOPIC:.0f}% in: {', '.join(low)}")
    print("; ".join(why), file=sys.stderr)
    sys.exit(1)
PY
rc=$?
[ $rc = 0 ] || fail "not yet at the bar (80% overall, 60% in every topic). Study the weakest topics above, then answer again."
pass "you know the mechanisms well enough to explain them under pressure."
