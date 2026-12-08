#!/usr/bin/env bash
# l01 verify: grades work/roadmap.json against the scenario pack in scenario/.
# Every number is recomputed here from the data, with the rules in README.md, and the
# learner's file is checked against it: the ranking of pain areas, the three "now" items,
# evidence that points at real rows of the right kind, baselines that match the data, a
# pilot team the data supports, and the required sections. No prose is graded.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

F="$DRILL_DIR/work/roadmap.json"
[ -f "$F" ] || fail "work/roadmap.json is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR/scenario" "$F" <<'PY'
import csv, json, statistics, sys, datetime as dt

D, F = sys.argv[1], sys.argv[2]
Z = dt.timezone.utc
Q0, Q1 = dt.datetime(2026, 7, 1, tzinfo=Z), dt.datetime(2026, 10, 1, tzinfo=Z)
problems = []
def bad(msg): problems.append(msg)
def ts(s): return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))

# ------------------------------------------------------------ the facts ----
areas = json.load(open(f"{D}/pain-areas.json"))["pain_areas"]
cat2a = {c: a for a, v in areas.items() for c in v["ticket_categories"]}
cause2a = {c: a for a, v in areas.items() for c in v["incident_causes"]}
q2a = {v["survey_question"]: a for a, v in areas.items()}
hours = {a: 0.0 for a in areas}
count = {a: 0 for a in areas}
tickets, incidents = {}, {}
for r in csv.DictReader(open(f"{D}/tickets.csv")):
    if r["id"] in tickets:
        continue
    tickets[r["id"]] = r
    o = ts(r["opened"])
    if not (Q0 <= o < Q1):
        r["_in"] = False
        continue
    r["_in"] = True
    c = ts(r["closed"]) if r["closed"] else Q1
    a = cat2a[r["category"]]
    hours[a] += int(r["toil_minutes"]) / 60 + 0.25 * (c - o).total_seconds() / 3600
    count[a] += 1
for r in csv.DictReader(open(f"{D}/incidents.csv")):
    incidents[r["id"]] = r
    s = ts(r["start"])
    r["_in"] = Q0 <= s < Q1
    if r["_in"]:
        hours[cause2a[r["cause"]]] += (ts(r["end"]) - s).total_seconds() / 3600 * int(r["responders"])
rank = sorted(hours, key=lambda a: -hours[a])
survey = list(csv.DictReader(open(f"{D}/survey.csv")))
score = {a: statistics.mean(int(r[v["survey_question"]]) for r in survey) for a, v in areas.items()}
worst = min(score, key=score.get)
catalog = {s["name"]: s for s in json.load(open(f"{D}/catalog.json"))["services"]}
teams = sorted({s["team"] for s in catalog.values()})
lead = {t: statistics.median(s["lead_time_p50_hours"] for s in catalog.values() if s["team"] == t) for t in teams}
willing = {t: sum(1 for r in survey if r["team"] == t and r["willing_to_pilot"] == "yes") for t in teams}
slow_half = sorted(teams, key=lambda t: -lead[t])[: len(teams) // 2]
adoption = sum(1 for s in catalog.values() if s["golden_path"]) / len(catalog)
controls = {c["id"] for c in json.load(open(f"{D}/compliance.json"))["controls"]}

# ----------------------------------------------------------- the file ----
try:
    R = json.load(open(F))
except Exception as e:
    print(f"work/roadmap.json is not valid JSON: {e}", file=sys.stderr); sys.exit(1)
if not isinstance(R, dict):
    print("work/roadmap.json must be a JSON object", file=sys.stderr); sys.exit(1)

def is_str(x, n=1): return isinstance(x, str) and len(x.strip()) >= n
def is_num(x): return isinstance(x, (int, float)) and not isinstance(x, bool)
def close(got, want, rel=0.02, absol=0.0):
    return is_num(got) and abs(got - want) <= max(abs(want) * rel, absol)

def ref_kind(ref):
    """Returns (source, area or None) for a valid evidence reference, else (None, reason)."""
    if not isinstance(ref, str) or "#" not in ref:
        return None, f"{ref!r} is not of the form <file>#<key>"
    src, key = ref.split("#", 1)
    if src == "tickets.csv":
        r = tickets.get(key)
        if r is None: return None, f"{ref}: no such ticket"
        if not r["_in"]: return None, f"{ref}: opened outside the quarter"
        return src, cat2a[r["category"]]
    if src == "incidents.csv":
        r = incidents.get(key)
        if r is None: return None, f"{ref}: no such incident"
        if not r["_in"]: return None, f"{ref}: started outside the quarter"
        return src, cause2a[r["cause"]]
    if src == "survey.csv":
        if key not in q2a: return None, f"{ref}: no such survey question"
        return src, q2a[key]
    if src == "catalog.json":
        if key not in catalog: return None, f"{ref}: no such service"
        return src, "*"
    if src == "compliance.json":
        if key not in controls: return None, f"{ref}: no such control"
        return src, "*"
    return None, f"{ref}: unknown source file {src!r}"

# vision and users
if not is_str(R.get("vision"), 20):
    bad("vision: a sentence or more (20+ characters) is required")
users = R.get("users")
if not (isinstance(users, list) and len(users) >= 2 and all(isinstance(u, dict) and is_str(u.get("persona")) and is_str(u.get("needs")) for u in users)):
    bad("users: at least two entries, each with a non-empty persona and needs")

# problems: every pain area, ranked, with hours
P = R.get("problems")
if not (isinstance(P, list) and all(isinstance(p, dict) for p in P)):
    bad("problems: must be a list of {pain_area, hours_lost_per_quarter}")
else:
    got = [p.get("pain_area") for p in P]
    if sorted(map(str, got)) != sorted(areas):
        bad(f"problems: must list each of the {len(areas)} pain areas in pain-areas.json exactly once")
    else:
        for i, p in enumerate(P):
            a = p["pain_area"]
            if not close(p.get("hours_lost_per_quarter"), hours[a]):
                bad(f"problems: hours_lost_per_quarter for {a} does not match the data (within 2%); check the window, duplicates, open tickets and incidents")
        if got != rank:
            bad("problems: not in descending order of hours lost (the order the data gives)")

# roadmap items
items = R.get("roadmap")
METRICS = {"hours_lost_per_quarter": "down", "ticket_count": "down", "survey_score": "up",
           "golden_path_adoption": "up", "lead_time_p50_hours": "down"}
if not (isinstance(items, list) and items and all(isinstance(i, dict) for i in items)):
    bad("roadmap: must be a non-empty list of items")
    items = []
ids = set()
for it in items:
    iid = it.get("id", "?")
    if iid in ids: bad(f"roadmap {iid}: duplicate id")
    ids.add(iid)
    if not is_str(it.get("title")): bad(f"roadmap {iid}: title is required")
    if it.get("horizon") not in ("now", "next", "later"): bad(f"roadmap {iid}: horizon must be now, next or later")
    if it.get("kind") not in ("golden-path", "guardrail", "gate", "enablement", "deprecation"):
        bad(f"roadmap {iid}: kind must be golden-path, guardrail, gate, enablement or deprecation")
    if it.get("interaction_mode") not in ("x-as-a-service", "collaboration", "facilitation"):
        bad(f"roadmap {iid}: interaction_mode must be x-as-a-service, collaboration or facilitation")
    a = it.get("pain_area")
    if a not in areas:
        bad(f"roadmap {iid}: pain_area must be one of the pain areas in pain-areas.json"); continue
    ev = it.get("evidence")
    if not isinstance(ev, list) or len(ev) < 3:
        bad(f"roadmap {iid}: at least 3 evidence references are required"); ev = []
    relevant, sources = 0, set()
    for ref in ev:
        src, what = ref_kind(ref)
        if src is None:
            bad(f"roadmap {iid}: evidence {what}"); continue
        sources.add(src)
        if what == a:
            relevant += 1
        elif what != "*":
            bad(f"roadmap {iid}: evidence {ref} belongs to pain area {what}, not {a}")
    if relevant < 2:
        bad(f"roadmap {iid}: at least 2 evidence references must be tickets, incidents or survey questions of pain area {a}")
    if it.get("horizon") == "now" and len(sources) < 2:
        bad(f"roadmap {iid}: a 'now' item needs evidence from at least two different source files")
    m = it.get("success_metric")
    if not isinstance(m, dict) or m.get("name") not in METRICS:
        bad(f"roadmap {iid}: success_metric.name must be one of {', '.join(METRICS)}"); continue
    base, target = m.get("baseline"), m.get("target")
    if not (is_num(base) and is_num(target)):
        bad(f"roadmap {iid}: success_metric needs a numeric baseline and target"); continue
    name = m["name"]
    if name == "hours_lost_per_quarter" and not close(base, hours[a]):
        bad(f"roadmap {iid}: baseline hours_lost_per_quarter for {a} does not match the data")
    elif name == "ticket_count" and base != count[a]:
        bad(f"roadmap {iid}: baseline ticket_count for {a} does not match the data")
    elif name == "survey_score" and not close(base, score[a], 0, 0.05):
        bad(f"roadmap {iid}: baseline survey_score for {a} does not match the data (mean of {areas[a]['survey_question']}, within 0.05)")
    elif name == "golden_path_adoption" and not close(base, adoption, 0, 0.01):
        bad(f"roadmap {iid}: baseline golden_path_adoption does not match the catalog (a fraction 0-1, within 0.01)")
    elif name == "lead_time_p50_hours":
        team = m.get("team")
        if team not in lead:
            bad(f"roadmap {iid}: a lead_time_p50_hours metric needs a team that exists in the catalog")
        elif not close(base, lead[team]):
            bad(f"roadmap {iid}: baseline lead_time_p50_hours for {team} does not match the catalog (median of its services)")
    if (METRICS[name] == "down" and not target < base) or (METRICS[name] == "up" and not target > base):
        bad(f"roadmap {iid}: the target must be better than the baseline ({'lower' if METRICS[name] == 'down' else 'higher'})")

now = [it.get("pain_area") for it in items if it.get("horizon") == "now"]
if len(now) != 3:
    bad(f"roadmap: exactly 3 items must have horizon 'now' (found {len(now)}); a team can't do more at once")
elif set(now) != set(rank[:3]):
    bad("roadmap: the 3 'now' items do not address the 3 pain areas that cost the most hours")
if worst not in {it.get("pain_area") for it in items}:
    bad("roadmap: the pain area developers rate worst in the survey is not on the roadmap at all (any horizon)")

# not doing, deprecations
nd = R.get("not_doing")
if not (isinstance(nd, list) and nd):
    bad("not_doing: at least one entry is required")
else:
    for i, n in enumerate(nd):
        if not (isinstance(n, dict) and is_str(n.get("request")) and is_str(n.get("reason"))):
            bad(f"not_doing[{i}]: needs request and reason"); continue
        ev = n.get("evidence")
        if not (isinstance(ev, list) and ev):
            bad(f"not_doing[{i}]: needs at least one evidence reference"); continue
        for ref in ev:
            src, what = ref_kind(ref)
            if src is None: bad(f"not_doing[{i}]: evidence {what}")
dep = R.get("deprecations")
if not (isinstance(dep, list) and dep):
    bad("deprecations: at least one entry is required")
else:
    for i, d in enumerate(dep):
        if not (isinstance(d, dict) and is_str(d.get("what")) and is_str(d.get("replacement"))):
            bad(f"deprecations[{i}]: needs what and replacement"); continue
        try:
            an, rm = dt.date.fromisoformat(d.get("announce", "")), dt.date.fromisoformat(d.get("remove", ""))
        except (TypeError, ValueError):
            bad(f"deprecations[{i}]: announce and remove must be YYYY-MM-DD dates"); continue
        if an < dt.date(2026, 10, 1):
            bad(f"deprecations[{i}]: announce is in the past (the plan starts 2026-10-01)")
        if (rm - an).days < 90:
            bad(f"deprecations[{i}]: the policy is at least 90 days between announce and remove")

# paved road
pr = R.get("paved_road")
if not isinstance(pr, dict):
    bad("paved_road: an object is required")
else:
    if not is_str(pr.get("name")): bad("paved_road.name is required")
    steps = pr.get("steps")
    if not (isinstance(steps, list) and len(steps) >= 4 and all(is_str(s) for s in steps)):
        bad("paved_road.steps: at least 4 non-empty steps")
    pts = pr.get("pilot_teams")
    if not (isinstance(pts, list) and 1 <= len(pts) <= 2 and all(isinstance(p, dict) for p in pts)):
        bad("paved_road.pilot_teams: 1 or 2 teams")
    else:
        for p in pts:
            t = p.get("team")
            if t not in lead:
                bad(f"paved_road.pilot_teams: {t!r} is not a team in the catalog"); continue
            if not close(p.get("lead_time_p50_hours"), lead[t]):
                bad(f"paved_road.pilot_teams {t}: lead_time_p50_hours does not match the catalog (median of its services)")
            if p.get("willing_respondents") != willing[t]:
                bad(f"paved_road.pilot_teams {t}: willing_respondents does not match the survey")
            if t not in slow_half:
                bad(f"paved_road.pilot_teams {t}: not in the slower half of teams by lead time, so a pilot there proves little")
            elif willing[t] < 2:
                bad(f"paved_road.pilot_teams {t}: fewer than 2 people there said they would pilot; a pilot needs volunteers")
    if not close(pr.get("adoption_baseline"), adoption, 0, 0.01):
        bad("paved_road.adoption_baseline: does not match the share of catalog services on the golden path (0-1, within 0.01)")
    g = pr.get("guardrails")
    if not (isinstance(g, list) and len(g) >= 2 and all(isinstance(x, dict) and is_str(x.get("control")) and x.get("kind") in ("preventive", "detective") for x in g)):
        bad("paved_road.guardrails: at least 2, each {control, kind: preventive|detective}")
    gates = pr.get("gates")
    if not isinstance(gates, list):
        bad("paved_road.gates: a list is required (it may be short)")
    else:
        for i, x in enumerate(gates):
            ref = x.get("compliance_ref") if isinstance(x, dict) else None
            if not (isinstance(x, dict) and is_str(x.get("control"))):
                bad(f"paved_road.gates[{i}]: needs control"); continue
            src, what = ref_kind(ref) if ref else (None, "missing")
            if src != "compliance.json":
                bad(f"paved_road.gates[{i}]: every gate must cite the compliance control that requires it (compliance.json#<id>)")
    if not is_str(pr.get("escape_hatch"), 10): bad("paved_road.escape_hatch: say how a team leaves the road (10+ characters)")
    for k in ("platform_owns", "team_owns"):
        v = pr.get(k)
        if not (isinstance(v, list) and v and all(is_str(s) for s in v)):
            bad(f"paved_road.{k}: a non-empty list")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems[:40]:
        print(f"  - {p}", file=sys.stderr)
    if len(problems) > 40:
        print(f"  ... and {len(problems) - 40} more", file=sys.stderr)
    sys.exit(1)
PY
rc=$?
[ $rc = 0 ] || fail "work/roadmap.json does not meet the contract (list above)."
pass "the roadmap ranks what the data says costs most, cites real evidence, and the paved road starts with a pilot the data supports."
