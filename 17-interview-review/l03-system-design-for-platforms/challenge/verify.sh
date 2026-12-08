#!/usr/bin/env bash
# l03 verify: checks the STRUCTURE and ARITHMETIC of work/design.md, never its prose.
#   - every section of the template is present and no TODO is left
#   - enough requirements, constraints and open questions to discuss
#   - SLOs are well-formed and one matches the given availability target
#   - the capacity numbers match inputs.yaml (recomputed here, within 2%)
#   - at least 6 distinct failure modes, each with blast radius, detection and mitigation
#   - a trade-off table with at least 3 real alternatives
#   - a migration plan of at least 3 phases, each with exit criteria and a rollback
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
python3 -c 'import yaml' 2>/dev/null || unrunnable "python3 needs PyYAML (pip install pyyaml, or apt install python3-yaml)."

F="$DRILL_DIR/work/design.md"
[ -f "$F" ] || fail "work/design.md is missing. Run ./setup.sh first."

python3 - "$DRILL_DIR/inputs.yaml" "$F" <<'PY'
import math, re, sys, yaml
I = yaml.safe_load(open(sys.argv[1]))
doc = open(sys.argv[2]).read()
problems = []
bad = problems.append

todos = len(re.findall(r"\bTODO\b", doc))
if todos:
    bad(f"{todos} TODO marker(s) left")

# split into ## sections
secs, cur = {}, None
for line in doc.splitlines():
    m = re.match(r"^##\s+(?!#)(.*)", line)
    if m:
        cur = m.group(1).strip().lower(); secs[cur] = []
    elif cur is not None:
        secs[cur].append(line)
def section(*keys):
    for name, body in secs.items():
        if any(k in name for k in keys):
            return body
    return None
NEED = {"requirements": ("requirement",), "constraints": ("constraint",), "SLOs": ("slo",),
        "capacity": ("capacity",), "architecture": ("architecture",), "failure modes": ("failure",),
        "trade-offs": ("trade-off", "tradeoff", "trade off"), "migration plan": ("migration",),
        "open questions": ("open question",)}
S = {}
for label, keys in NEED.items():
    S[label] = section(*keys)
    if S[label] is None:
        bad(f"no '## ...' section for {label}")

def bullets(lines):
    return [l for l in lines if re.match(r"^\s*[-*]\s+\S", l)]
def subsections(lines):
    out, cur = {}, None
    for l in lines:
        m = re.match(r"^###\s+(.*)", l)
        if m: cur = m.group(1).strip().lower(); out[cur] = []
        elif cur is not None: out[cur].append(l)
    return out
def yaml_block(lines, label):
    txt = "\n".join(lines)
    m = re.search(r"```ya?ml\s*\n(.*?)```", txt, re.S)
    if not m:
        bad(f"{label}: no ```yaml block"); return None
    try:
        return yaml.safe_load(m.group(1))
    except yaml.YAMLError as e:
        bad(f"{label}: the yaml block does not parse: {e}"); return None
def table(lines, label, cols):
    rows = [l.strip() for l in lines if l.strip().startswith("|")]
    if len(rows) < 2:
        bad(f"{label}: no table"); return []
    head = [c.strip().lower() for c in rows[0].strip("|").split("|")]
    if len(head) != len(cols) or any(c not in h for c, h in zip(cols, head)):
        bad(f"{label}: the table's columns must be {' | '.join(cols)}"); return []
    out = []
    for r in rows[2:]:
        cells = [c.strip() for c in r.strip("|").split("|")]
        if len(cells) != len(cols):
            bad(f"{label}: a row has {len(cells)} cells, not {len(cols)}: {r[:60]}"); continue
        out.append(cells)
    return out
num = lambda v: isinstance(v, (int, float)) and not isinstance(v, bool)

# requirements, constraints, open questions
if S["requirements"] is not None:
    sub = subsections(S["requirements"])
    for want in ("functional", "non-functional"):
        body = next((b for n, b in sub.items() if n.startswith(want)), None)
        if body is None: bad(f"requirements: no '### {want.capitalize()}' subsection")
        elif len(bullets(body)) < 3: bad(f"requirements: at least 3 {want} requirements")
if S["constraints"] is not None and len(bullets(S["constraints"])) < 3:
    bad("constraints: at least 3")
if S["open questions"] is not None and len(bullets(S["open questions"])) < 2:
    bad("open questions: at least 2")

# SLOs
if S["SLOs"] is not None:
    y = yaml_block(S["SLOs"], "SLOs")
    slos = y.get("slos") if isinstance(y, dict) else None
    if not (isinstance(slos, list) and len(slos) >= 2):
        bad("SLOs: at least 2 entries under slos:")
    else:
        match = False
        for i, s in enumerate(slos):
            if not (isinstance(s, dict) and all(isinstance(s.get(k), str) and s[k].strip() for k in ("name", "sli"))):
                bad(f"SLOs[{i}]: needs a name and an sli"); continue
            o, w = s.get("objective"), s.get("window_days")
            if not (num(o) and 0 < o < 100): bad(f"SLOs[{i}]: objective must be a percentage between 0 and 100")
            if not (isinstance(w, int) and w > 0): bad(f"SLOs[{i}]: window_days must be a positive whole number")
            if num(o) and abs(o - I["availability_slo_percent"]) < 1e-9 and w == I["slo_window_days"]:
                match = True
        if not match:
            bad("SLOs: none matches the availability target and window given in inputs.yaml")

# capacity
if S["capacity"] is not None:
    y = yaml_block(S["capacity"], "capacity")
    c = y.get("capacity") if isinstance(y, dict) else None
    if not isinstance(c, dict):
        bad("capacity: the yaml block needs a capacity: mapping")
    else:
        nodes = I["regions"] * I["clusters_per_region"] * I["nodes_per_cluster"]
        pph = nodes * I["peak_pulls_per_node_per_hour"]
        fleet = pph / 3600 * I["mb_per_pull"] * 8 / 1000
        region = fleet / I["regions"]
        want = {
            "total_nodes": nodes,
            "peak_pulls_per_second": pph / 3600,
            "peak_fleet_gbps": fleet,
            "peak_region_gbps": region,
            "mirror_replicas_per_region": math.ceil(region / I["replica_throughput_gbps"] - 1e-9) + 1,
            "upstream_gb_per_hour_peak": pph * (1 - I["mirror_hit_ratio"]) * I["mb_per_pull"] / 1000,
            "storage_tb_per_region": I["unique_image_versions"] * I["mb_per_image_version"] * (1 + I["storage_headroom"]) / 1e6,
            "error_budget_minutes": I["slo_window_days"] * 24 * 60 * (1 - I["availability_slo_percent"] / 100),
        }
        exact = {"total_nodes", "mirror_replicas_per_region"}
        wrong = []
        for k, w in want.items():
            g = c.get(k)
            if not num(g):
                wrong.append(f"{k} (missing or not a number)")
            elif (k in exact and g != w) or (k not in exact and abs(g - w) > 0.02 * abs(w)):
                wrong.append(k)
        if wrong:
            bad("capacity: does not follow from inputs.yaml: " + ", ".join(wrong))

# architecture
if S["architecture"] is not None:
    words = len(re.findall(r"\w+", "\n".join(S["architecture"])))
    if words < 80: bad(f"architecture: {words} words; describe the components and the pull path (80+ words)")

# failure modes
if S["failure modes"] is not None:
    rows = table(S["failure modes"], "failure modes", ["failure", "blast radius", "detection", "mitigation"])
    good = [r for r in rows if all(len(re.findall(r"\w+", x)) >= 2 for x in r)]
    if len(good) < len(rows): bad("failure modes: every cell needs at least a couple of words")
    if len({r[0].lower() for r in good}) < 6: bad(f"failure modes: {len({r[0].lower() for r in good})} distinct; at least 6")

# trade-offs
if S["trade-offs"] is not None:
    rows = table(S["trade-offs"], "trade-offs", ["decision", "chosen", "alternative", "why"])
    real = [r for r in rows if all(x.strip() for x in r) and r[1].lower() != r[2].lower()]
    if len(real) < 3: bad(f"trade-offs: {len(real)} complete row(s) with a real alternative; at least 3")

# migration
if S["migration plan"] is not None:
    phases = {n: b for n, b in subsections(S["migration plan"]).items() if n.startswith("phase")}
    if len(phases) < 3:
        bad(f"migration plan: {len(phases)} '### Phase' subsection(s); at least 3")
    for n, b in phases.items():
        for k in ("exit criteria", "rollback"):
            line = next((l for l in bullets(b) if re.match(rf"^\s*[-*]\s+{k}\s*:", l, re.I)), None)
            if not line or len(re.findall(r"\w+", line.split(":", 1)[1])) < 3:
                bad(f"migration plan: '{n}' needs a '- {k.capitalize()}: ...' line (3+ words)")

if problems:
    print(f"{len(problems)} problem(s):", file=sys.stderr)
    for p in problems: print(f"  - {p}", file=sys.stderr)
    sys.exit(1)
PY
rc=$?
[ $rc = 0 ] || fail "work/design.md is not ready for review yet (list above)."
pass "the design has every section, its numbers add up, and each risk has detection, mitigation and a way back."
