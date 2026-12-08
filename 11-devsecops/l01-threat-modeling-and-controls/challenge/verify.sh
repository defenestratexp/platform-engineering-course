#!/usr/bin/env bash
# l01 verify: grades the three files in work/ against the assessment package.
#
#   matrix.csv  every required control appears once; its evidence list contains the
#               artifacts an assessor needs and nothing that says nothing about that
#               control; its status (met, or partial/gap) matches what the evidence shows.
#               The expected answers are stored as salted hashes, not in plain text.
#   poam.csv    every control you marked partial or gap has a POA&M row with a weakness,
#               an owner and a future completion date; overdue scan findings are named.
#   stride.csv  at least eight threats, every STRIDE category covered, real component
#               names from platform.md, a mitigation, and well-formed 800-53 control IDs.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

W="$DRILL_DIR/work"
[ -d "$W" ] || fail "work/ does not exist. Run ./setup.sh first."
for f in matrix.csv poam.csv stride.csv; do
    [ -f "$W/$f" ] || fail "work/$f is missing. Run ./setup.sh again, or restore it from starter/."
done

out=$(python3 - "$W" <<'PY'
import csv, hashlib, json, re, sys, datetime, os
W = sys.argv[1]
problems = []
def p(msg): problems.append(msg)
def h(*parts): return hashlib.sha256(("m11-l01|" + "|".join(parts)).encode()).hexdigest()[:20]

KEY = json.loads('{"AC-4":{"core":1,"h":{"1bb2ce1bcf3b11889cf4":"core","d27075dbea3cf43ae9e5":"ok"},"s":"2db29fddb351cf4d01d7"},"AC-6":{"core":1,"h":{"9b941f7efa2dc2d07513":"core","13ade601ba83dbdb2fc3":"ok"},"s":"4b171b9a7d3354deb693"},"AU-2":{"core":1,"h":{"8494925063ae04da43e9":"core","4cc67bccdcdc09704a99":"ok","dcb755b3656a9541dcbb":"ok"},"s":"c9dadf39dc5bae2f316c"},"AU-9":{"core":1,"h":{"bbeb8ee3531ed239190e":"core"},"s":"be31830d7e49dc4f415f"},"AU-11":{"core":1,"h":{"0592d29ba99023a0edbf":"core"},"s":"4f425d143d1cbd55d6ff"},"CA-5":{"core":2,"h":{"961fe21f3370446af0a4":"core","1d2ef3788c536210764e":"core"},"s":"b2ae432cf817adad410c"},"CM-3":{"core":1,"h":{"b6ec3b44e51f61de6d92":"core","8f166f770dd2f5282069":"ok"},"s":"7460efc0d71312f3fa3a"},"CM-7":{"core":1,"h":{"8a8098bfc909c5d51d07":"core","d0c1a36909a7e8d0b7e9":"ok","d9499582513b4a813e0c":"ok","c6c59832089e87b20bbc":"ok"},"s":"748cac67b2dcd24fb4ce"},"CP-9":{"core":1,"h":{"8e5991e06b572e2ef109":"core"},"s":"efbe0ee4860cdb56fe40"},"RA-5":{"core":1,"h":{"a184ab963a3f15abcccc":"core","480a8cc26062e08125c0":"ok"},"s":"34271d5b07668d714958"},"SC-7":{"core":1,"h":{"d50e1382167f318820e9":"core","1ccd7157b015f8630897":"ok","c330c98891ece6c6a67e":"ok"},"s":"db315fc1b7e821df6eed"},"SC-8":{"core":2,"h":{"084c7235db57f8a3bf92":"core","2add6ef43d35d55e9e74":"core"},"s":"455caa797153414320b1"},"SC-28":{"core":1,"h":{"d1dd5098d7fad86498bf":"core","12cf16c06349c70d6dbd":"ok","4de8dcb4e9d848655f0a":"ok","5f50def62006f5c37c78":"ok","8c71a6c9ccfca81112c0":"ok"},"s":"2e20795be3371c490961"},"SI-2":{"core":1,"h":{"e95708a5fdd73e384519":"core","740381c2dd07d3b16c2b":"ok"},"s":"22a87540e8d836c10a45"},"SI-4":{"core":1,"h":{"c11503fa9067b992670a":"core","8208e9f38d7f22c91f37":"ok","487b926a42a8731697c8":"ok"},"s":"fd7228385f74f2133cbf"},"SI-7":{"core":1,"h":{"1a7cf146f1715d5980ed":"core","dde422b577852ab1e8b5":"ok"},"s":"0019ecebf2f9531a8bf8"}}')
EV_IDS = {"EV-%02d" % i for i in range(1, 17)}
EVIDENCE_DATE = datetime.date(2026, 11, 15)

def rows(name):
    with open(os.path.join(W, name), newline="") as f:
        lines = [l for l in f if l.strip() and not l.lstrip().startswith("#")]
    return list(csv.DictReader(lines))

def norm(s): return (s or "").strip()

# ---------------------------------------------------------------- matrix.csv
try:
    matrix = rows("matrix.csv")
except Exception as e:
    print(json.dumps({"problems": ["matrix.csv does not parse as CSV: %s" % e]})); sys.exit()
need_cols = {"control", "evidence", "status", "notes"}
if not matrix or not need_cols <= set(matrix[0].keys()):
    p("matrix.csv must keep the header: control,evidence,status,notes")
    matrix = []
seen = {}
for r in matrix:
    c = norm(r.get("control")).upper()
    if c in seen: p("matrix.csv: %s appears more than once." % c)
    seen[c] = r
not_met = set()
wrong_evidence, wrong_status = [], []
for c, k in KEY.items():
    r = seen.get(c)
    if r is None:
        p("matrix.csv: control %s is missing." % c); continue
    ev = [e.strip().upper() for e in re.split(r"[;,\s]+", norm(r.get("evidence"))) if e.strip()]
    ev = ["EV-%02d" % int(m.group(1)) if (m := re.fullmatch(r"EV-?(\d{1,2})", e)) else e for e in ev]
    bad_ids = [e for e in ev if e not in EV_IDS]
    status = norm(r.get("status")).lower()
    if not ev:
        p("matrix.csv: %s cites no evidence." % c); continue
    if bad_ids:
        p("matrix.csv: %s cites %s, which is not an evidence ID (EV-01 ... EV-16)." % (c, ", ".join(bad_ids))); continue
    if status not in ("met", "partial", "gap"):
        p("matrix.csv: %s has status %r; use met, partial or gap." % (c, status)); continue
    tags = [k["h"].get(h(c, e)) for e in set(ev)]
    if None in tags or tags.count("core") != k["core"]:
        wrong_evidence.append(c)
    cls = "met" if status == "met" else "not"
    if h(c, cls) != k["s"]:
        wrong_status.append(c)
    if cls == "not":
        not_met.add(c)
        if len(norm(r.get("notes"))) < 15:
            p("matrix.csv: %s is %s, so its notes must say what is missing (a sentence, not a word)." % (c, status))
extra = set(seen) - set(KEY) - {""}
if extra:
    p("matrix.csv: unexpected control rows %s. Keep exactly the sixteen in the template." % ", ".join(sorted(extra)))
for c in wrong_evidence:
    p("matrix.csv: %s: the evidence doesn't hold up. Either an artifact the assessor needs for this "
      "control is missing, or a cited one says nothing about it. Read the SSP statement again." % c)
for c in wrong_status:
    p("matrix.csv: %s: the status doesn't match what the evidence shows against the SSP statement." % c)

# ---------------------------------------------------------------- poam.csv
try:
    poam = rows("poam.csv")
except Exception as e:
    poam = []; p("poam.csv does not parse as CSV: %s" % e)
need = {"control", "weakness", "evidence", "owner", "scheduled_completion", "milestone"}
if poam and not need <= set(poam[0].keys()):
    p("poam.csv must keep the header: " + ",".join(sorted(need))); poam = []
by_ctrl = {}
for r in poam:
    c = norm(r.get("control")).upper()
    by_ctrl.setdefault(c, []).append(r)
    if len(norm(r.get("weakness"))) < 15:
        p("poam.csv: the %s row needs a weakness description (what is wrong, specifically)." % c)
    if not norm(r.get("owner")):
        p("poam.csv: the %s row has no owner." % c)
    if not norm(r.get("milestone")):
        p("poam.csv: the %s row has no milestone (the next concrete step)." % c)
    try:
        d = datetime.date.fromisoformat(norm(r.get("scheduled_completion")))
        if d <= EVIDENCE_DATE:
            p("poam.csv: the %s row's scheduled_completion %s is not after the evidence date %s." % (c, d, EVIDENCE_DATE))
    except ValueError:
        p("poam.csv: the %s row's scheduled_completion must be a YYYY-MM-DD date." % c)
for c in sorted(not_met):
    if c not in by_ctrl:
        p("poam.csv: you marked %s as not met, but there is no POA&M row for it." % c)
# Overdue scan findings (past their remediation window on the evidence date, not already
# on the POA&M) must be named in a POA&M weakness.
try:
    with open(os.path.join(os.path.dirname(W), "package", "evidence", "EV-11-vulnerability-summary.json")) as f:
        vulns = json.load(f)
    window = {"CRITICAL": 30, "HIGH": 30, "MEDIUM": 90, "LOW": 180}
    all_weakness = " ".join(norm(r.get("weakness")) for r in poam).upper()
    for v in vulns.get("openFindings", []):
        age = (EVIDENCE_DATE - datetime.date.fromisoformat(v["firstSeen"])).days
        if age > window.get(v["severity"], 180) and not v.get("poamId") and v["cve"].upper() not in all_weakness:
            p("poam.csv: an overdue scan finding with no POA&M entry is not named in any weakness. "
              "Name findings by their identifier.")
except (OSError, ValueError, KeyError):
    p("package/evidence/EV-11-vulnerability-summary.json is missing or damaged; restore it from Git.")

# ---------------------------------------------------------------- stride.csv
try:
    stride = rows("stride.csv")
except Exception as e:
    stride = []; p("stride.csv does not parse as CSV: %s" % e)
need = {"id", "category", "component", "threat", "mitigation", "controls"}
if stride and not need <= set(stride[0].keys()):
    p("stride.csv must keep the header: id,category,component,threat,mitigation,controls"); stride = []
CATS = {"S": "spoofing", "T": "tampering", "R": "repudiation", "I": "information disclosure",
        "D": "denial of service", "E": "elevation of privilege"}
COMPONENTS = {"ci-runner", "artifact-registry", "gke-control-plane", "argocd", "tenant-workload",
              "cloud-storage", "audit-log-pipeline", "kms"}
FAMILIES = {"AC", "AT", "AU", "CA", "CM", "CP", "IA", "IR", "MA", "MP", "PE", "PL", "PM", "PS",
            "PT", "RA", "SA", "SC", "SI", "SR"}
cats_seen, comps_seen = set(), set()
if len(stride) < 8:
    p("stride.csv has %d threat rows; at least 8 are needed." % len(stride))
for i, r in enumerate(stride, 1):
    rid = norm(r.get("id")) or "row %d" % i
    cat = norm(r.get("category")).lower()
    letter = next((k for k, v in CATS.items() if cat in (k.lower(), v)), None)
    if not letter:
        p("stride.csv %s: category %r is not a STRIDE category (S/T/R/I/D/E or the full name)." % (rid, r.get("category")))
    else:
        cats_seen.add(letter)
    comp = norm(r.get("component"))
    if comp not in COMPONENTS:
        p("stride.csv %s: component %r is not one of the components in platform.md." % (rid, comp))
    else:
        comps_seen.add(comp)
    if len(norm(r.get("threat"))) < 20:
        p("stride.csv %s: describe the threat in a sentence (who does what, through which path)." % rid)
    if len(norm(r.get("mitigation"))) < 20:
        p("stride.csv %s: describe the mitigation in a sentence (which control or feature stops it)." % rid)
    ctrls = [c for c in re.split(r"[;,\s]+", norm(r.get("controls"))) if c]
    if not ctrls:
        p("stride.csv %s: name at least one 800-53 control." % rid)
    for c in ctrls:
        m = re.fullmatch(r"([A-Z]{2})-(\d{1,2})(\(\d{1,2}\))?", c.upper())
        if not m or m.group(1) not in FAMILIES:
            p("stride.csv %s: %r is not a well-formed NIST SP 800-53 control ID (like AC-6 or SC-7(5))." % (rid, c))
missing = [CATS[k] for k in "STRIDE" if k not in cats_seen]
if stride and missing:
    p("stride.csv: no threat in these STRIDE categories: %s." % ", ".join(missing))
if stride and len(comps_seen) < 4:
    p("stride.csv: threats cover only %d component(s); cover at least 4 of the platform's components." % len(comps_seen))

print(json.dumps({"problems": problems, "not_met": sorted(not_met), "threats": len(stride)}))
PY
) || unrunnable "the grader itself crashed; this is not your answer. Output: $out"

n=$(python3 -c 'import json,sys; print(len(json.loads(sys.argv[1])["problems"]))' "$out" 2>/dev/null) \
    || unrunnable "the grader produced no result: $out"
if [ "$n" -gt 0 ]; then
    python3 -c 'import json,sys; [print("  - " + x, file=sys.stderr) for x in json.loads(sys.argv[1])["problems"]]' "$out"
    fail "$n problem(s) with the assessment (above)."
fi
pass "sixteen controls mapped to the right evidence with the right status, gaps on the POA&M, and a STRIDE table covering all six categories"
