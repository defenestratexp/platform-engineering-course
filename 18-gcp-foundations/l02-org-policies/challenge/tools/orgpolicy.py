#!/usr/bin/env python3
"""A small, offline model of the Organization Policy Service, for the l02 challenge.

    orgpolicy.py validate
        Would the API accept work/policies.json and work/custom-constraints.json?
    orgpolicy.py effective NODE CONSTRAINT [--dry-run]
        The effective policy on a node, like `gcloud org-policies describe --effective`,
        plus where each part of it came from.
    orgpolicy.py check CASES.json [--only ID]
        Decide each proposed operation in a cases file (spec/cases.json): ALLOWED or DENIED,
        the constraints it violates, and any dry-run violations.

Policies use the v2 shape: {"name": "NODE/policies/CONSTRAINT", "spec": {...}, "dryRunSpec": {...}}
with spec.rules (values.allowedValues / values.deniedValues / allowAll / denyAll / enforce),
spec.inheritFromParent and spec.reset.

Evaluation, as this model implements it (the lesson explains each rule):
  * No policy on a node or its ancestors: the constraint's default.
  * List constraints: a policy replaces what it inherits, unless inheritFromParent is true;
    then its values merge with the parent's effective policy (allowed values union, denied
    values union, and a denied value stays denied). If no ancestor set a policy, there is
    nothing to merge with. An allowAll or denyAll rule sets the result outright.
  * Boolean constraints: the policy closest to the resource decides; no merging.
  * reset: true restores the constraint's default at that node, ignoring ancestors.
  * Dry run: the same computation using each node's dryRunSpec where it has one and its spec
    otherwise. A dry-run violation is reported and logged, never enforced.
  * Custom constraints: if the operation's resource type and method match, the CEL condition
    is evaluated on the resource; actionType ALLOW denies when it's false, DENY denies when
    it's true. They are enforced by a boolean-style policy on custom.NAME.

Not modelled: conditional rules (tags), under: prefixes, the managed constraints (v2) family,
propagation delay, and most constraints.
"""
import argparse
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CHALLENGE = os.path.dirname(HERE)


class PolicyError(Exception):
    pass


# --------------------------------------------------------------- CEL subset ----

TOK = re.compile(r"""\s*(?:
    (?P<str>"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')
  | (?P<num>-?\d+)
  | (?P<op>&&|\|\||==|!=|<=|>=|<|>|!|\(|\)|\[|\]|,)
  | (?P<ident>[A-Za-z_][A-Za-z0-9_.]*)
)""", re.X)


class Cel:
    """resource.FIELD.PATH, literals (strings, ints, true, false, lists), == != < <= > >=,
    in, && || !, parentheses, and .startsWith() / .endsWith() / .contains() on strings."""

    def __init__(self, src):
        self.src, self.toks, self.i = src, [], 0
        pos, s = 0, src.rstrip()
        while pos < len(s):
            m = TOK.match(s, pos)
            if not m or m.end() == pos:
                raise PolicyError(f"condition: can't parse near {s[pos:pos + 20]!r}")
            pos = m.end()
            for k in ("str", "num", "op", "ident"):
                if m.group(k) is not None:
                    v = m.group(k)
                    self.toks.append((k, v[1:-1] if k == "str" else int(v) if k == "num" else v))
                    break
        self.tree = self.p_or()
        if self.i != len(self.toks):
            raise PolicyError(f"condition: unexpected {self.toks[self.i][1]!r} in {src!r}")

    def peek(self):
        return self.toks[self.i] if self.i < len(self.toks) else (None, None)

    def take(self, v=None):
        t = self.peek()
        if t[0] is None or (v is not None and t[1] != v):
            raise PolicyError(f"condition: expected {v or 'more'} in {self.src!r}")
        self.i += 1
        return t

    def p_or(self):
        n = self.p_and()
        while self.peek() == ("op", "||"):
            self.take(); n = ("or", n, self.p_and())
        return n

    def p_and(self):
        n = self.p_not()
        while self.peek() == ("op", "&&"):
            self.take(); n = ("and", n, self.p_not())
        return n

    def p_not(self):
        if self.peek() == ("op", "!"):
            self.take(); return ("not", self.p_not())
        if self.peek() == ("op", "("):
            self.take(); n = self.p_or(); self.take(")"); return n
        left = self.p_val()
        t = self.peek()
        if t[0] == "op" and t[1] in ("==", "!=", "<", "<=", ">", ">="):
            self.take(); return ("cmp", t[1], left, self.p_val())
        if t == ("ident", "in"):
            self.take(); return ("in", left, self.p_val())
        return ("truthy", left)

    def p_val(self):
        k, v = self.take()
        if k in ("str", "num"):
            return ("lit", v)
        if k == "op" and v == "[":
            items = []
            while self.peek() != ("op", "]"):
                items.append(self.p_val()[1])
                if self.peek() == ("op", ","):
                    self.take()
            self.take("]")
            return ("lit", items)
        if k != "ident":
            raise PolicyError(f"condition: unexpected {v!r} in {self.src!r}")
        if v in ("true", "false"):
            return ("lit", v == "true")
        if not v.startswith("resource."):
            raise PolicyError(f"condition: unknown name {v!r} (custom constraints see the resource as resource.FIELD)")
        if self.peek() == ("op", "("):
            path, _, meth = v.rpartition(".")
            if meth not in ("startsWith", "endsWith", "contains"):
                raise PolicyError(f"condition: unsupported function {meth}()")
            self.take("("); k2, arg = self.take(); self.take(")")
            return ("call", path, meth, arg)
        return ("path", v)

    def eval(self, resource):
        return bool(self._ev(self.tree, {"resource": resource}))

    def _get(self, path, env):
        cur = env
        for part in path.split("."):
            if not isinstance(cur, dict) or part not in cur:
                return None
            cur = cur[part]
        return cur

    def _ev(self, n, env):
        k = n[0]
        if k == "or":
            return self._ev(n[1], env) or self._ev(n[2], env)
        if k == "and":
            return self._ev(n[1], env) and self._ev(n[2], env)
        if k == "not":
            return not self._ev(n[1], env)
        if k == "lit":
            return n[1]
        if k == "path":
            return self._get(n[1], env)
        if k == "truthy":
            return bool(self._ev(n[1], env))
        if k == "call":
            s = self._get(n[1], env)
            if not isinstance(s, str):
                return False
            return {"startsWith": s.startswith, "endsWith": s.endswith, "contains": s.__contains__}[n[2]](n[3])
        if k == "in":
            a, b = self._ev(n[1], env), self._ev(n[2], env)
            return isinstance(b, list) and a in b
        if k == "cmp":
            a, b = self._ev(n[2], env), self._ev(n[3], env)
            if n[1] == "==":
                return a == b
            if n[1] == "!=":
                return a != b
            if a is None or b is None or type(a) is not type(b):
                return False
            return {"<": a < b, "<=": a <= b, ">": a > b, ">=": a >= b}[n[1]]
        raise AssertionError(k)


# ------------------------------------------------------------------ model ----

def load(path):
    with open(path) as f:
        return json.load(f)


class Eff:
    """An effective list policy: allowed is None (no allow list) or a set; denied is a set;
    all_ is None, 'allow' or 'deny'; source lists where each part came from."""

    def __init__(self, all_=None, allowed=None, denied=None, source=None, from_policy=False):
        self.all_, self.allowed, self.denied = all_, allowed, denied or set()
        self.source = source or []
        self.from_policy = from_policy

    def permits(self, v):
        if self.all_ == "deny":
            return False
        if self.all_ == "allow":
            return True
        if v in self.denied:
            return False
        return self.allowed is None or v in self.allowed

    def describe(self):
        if self.all_:
            return f"{self.all_.upper()} ALL"
        parts = []
        if self.allowed is not None:
            parts.append("allowed: " + ", ".join(sorted(self.allowed)))
        if self.denied:
            parts.append("denied: " + ", ".join(sorted(self.denied)))
        return "; ".join(parts) or "ALLOW ALL (no values set)"


class Model:
    def __init__(self, policies, customs):
        h = load(os.path.join(CHALLENGE, "model", "hierarchy.json"))
        c = load(os.path.join(CHALLENGE, "model", "constraints.json"))
        self.nodes = {n["name"]: n for n in h["nodes"]}
        self.org = next(n for n in self.nodes if n.startswith("organizations/"))
        self.customer = h["directory"]
        self.org_sa_domains = set(h["org_service_account_domains"])
        self.constraints = c["constraints"]
        self.groups = {k: set(v) for k, v in c["value_groups"].items()}
        self.custom = {}
        for cc in customs:
            self._add_custom(cc)
        self.pol = {}
        for p in policies:
            self._add_policy(p)

    def _add_custom(self, cc):
        name = cc.get("name", "")
        m = re.fullmatch(r"organizations/(\d+)/customConstraints/(custom\.[A-Za-z0-9]+)", name)
        if not m:
            raise PolicyError(f"custom constraint name {name!r} must be organizations/ORG_ID/customConstraints/custom.NAME")
        if f"organizations/{m.group(1)}" != self.org:
            raise PolicyError(f"custom constraint {name}: not this organization")
        if cc.get("actionType") not in ("ALLOW", "DENY"):
            raise PolicyError(f"custom constraint {name}: actionType must be ALLOW or DENY")
        mts = cc.get("methodTypes") or []
        if not mts or any(x not in ("CREATE", "UPDATE", "DELETE") for x in mts):
            raise PolicyError(f"custom constraint {name}: methodTypes must be a non-empty list of CREATE / UPDATE / DELETE")
        if not cc.get("resourceTypes"):
            raise PolicyError(f"custom constraint {name}: resourceTypes is required")
        self.custom[m.group(2)] = {"def": cc, "cond": Cel(cc.get("condition", ""))}

    def _add_policy(self, p):
        name = p.get("name", "")
        m = re.fullmatch(r"((?:organizations|folders)/\d+|projects/[a-z][a-z0-9-]+)/policies/([A-Za-z0-9_.]+)", name)
        if not m:
            raise PolicyError(f"policy name {name!r} must be NODE/policies/CONSTRAINT (e.g. projects/shop-dev/policies/gcp.resourceLocations)")
        node, con = m.groups()
        if node not in self.nodes:
            raise PolicyError(f"{name}: {node} is not in model/hierarchy.json")
        ctype = self.ctype(con)
        if ctype is None:
            raise PolicyError(f"{name}: unknown constraint {con} (built-in ones are in model/constraints.json; custom ones need a definition)")
        if (node, con) in self.pol:
            raise PolicyError(f"{name}: two policies for the same constraint on the same node")
        for key in ("spec", "dryRunSpec"):
            s = p.get(key)
            if s is None:
                continue
            if s.get("reset") and s.get("rules"):
                raise PolicyError(f"{name}.{key}: reset can't be combined with rules")
            if s.get("inheritFromParent") and ctype != "list":
                raise PolicyError(f"{name}.{key}: inheritFromParent is only for list constraints")
            for r in s.get("rules") or []:
                if r.get("condition"):
                    raise PolicyError(f"{name}.{key}: conditional rules (tags) are not modelled in this challenge")
                if ctype == "list":
                    if "enforce" in r:
                        raise PolicyError(f"{name}.{key}: {con} is a list constraint; use values, allowAll or denyAll, not enforce")
                    vals = r.get("values") or {}
                    for v in (vals.get("allowedValues") or []) + (vals.get("deniedValues") or []):
                        if v.startswith("in:") and v not in self.groups:
                            raise PolicyError(f"{name}.{key}: unknown value group {v}")
                else:
                    if set(r) - {"enforce"}:
                        raise PolicyError(f"{name}.{key}: {con} is a boolean constraint; rules take only enforce")
        if p.get("spec") is None and p.get("dryRunSpec") is None:
            raise PolicyError(f"{name}: needs a spec, a dryRunSpec or both")
        self.pol[(node, con)] = p

    def ctype(self, con):
        if con in self.constraints:
            return self.constraints[con]["type"]
        if con in self.custom:
            return "boolean"
        return None

    def chain(self, node):
        out = []
        while node:
            out.append(node)
            node = self.nodes[node]["parent"]
        return list(reversed(out))   # org first

    def norm(self, v):
        v = v[3:] if v.startswith("is:") else v
        return v

    def expand(self, values):
        out = set()
        for v in values or []:
            v = self.norm(v)
            out |= self.groups.get(v, {v})
        return out

    def spec_at(self, node, con, dry):
        p = self.pol.get((node, con))
        if not p:
            return None
        if dry and p.get("dryRunSpec") is not None:
            return p["dryRunSpec"]
        return p.get("spec")

    def effective(self, node, con, dry=False):
        ctype = self.ctype(con)
        if ctype == "boolean":
            default = bool(self.constraints[con]["default"]) if con in self.constraints else False
            val, src = default, "constraint default"
            for n in self.chain(node):
                s = self.spec_at(n, con, dry)
                if s is None:
                    continue
                if s.get("reset"):
                    val, src = default, f"reset at {n}"
                    continue
                rules = s.get("rules") or []
                if rules:
                    val, src = bool(rules[0].get("enforce")), f"policy on {n}"
            return val, src
        eff = Eff(source=["constraint default (allow all)"])
        for n in self.chain(node):
            s = self.spec_at(n, con, dry)
            if s is None:
                continue
            if s.get("reset"):
                eff = Eff(source=[f"reset at {n}"])
                continue
            all_, allowed, denied = None, None, set()
            for r in s.get("rules") or []:
                if r.get("allowAll"):
                    all_ = "allow"
                elif r.get("denyAll"):
                    all_ = "deny"
                vals = r.get("values") or {}
                if vals.get("allowedValues"):
                    allowed = (allowed or set()) | self.expand(vals["allowedValues"])
                denied |= self.expand(vals.get("deniedValues"))
            if all_:
                eff = Eff(all_=all_, source=[f"{all_}All on {n}"], from_policy=True)
            elif s.get("inheritFromParent") and eff.from_policy:
                if eff.all_ == "deny":
                    eff = Eff(all_="deny", source=eff.source + [f"merge at {n} (parent denies all; deny wins)"], from_policy=True)
                elif eff.all_ == "allow" or eff.allowed is None or allowed is None:
                    eff = Eff(allowed=None, denied=eff.denied | denied, source=eff.source + [f"merged with {n}"], from_policy=True)
                else:
                    eff = Eff(allowed=eff.allowed | allowed, denied=eff.denied | denied, source=eff.source + [f"merged with {n}"], from_policy=True)
            else:
                eff = Eff(allowed=allowed, denied=denied, source=[f"policy on {n}" + (" (replaces what it inherits)" if eff.from_policy else "")], from_policy=True)
        return eff, " -> ".join(eff.source)

    # --- deciding operations ---

    def member_customer(self, m):
        if m in ("allUsers", "allAuthenticatedUsers"):
            return None
        email = m.split(":", 1)[-1]
        dom = email.rsplit("@", 1)[-1]
        if dom in self.org_sa_domains:
            return self.customer["example.com"]
        return self.customer.get(dom)

    def checks_for(self, case):
        """(constraint, value) pairs a list/boolean constraint must allow for this case."""
        op, r, proj = case["operation"], case.get("resource", {}), case["project"]
        out = []
        loc = (r.get("location") or r.get("zone") or "").lower()
        if op == "setIamPolicy":
            for m in r.get("members", []):
                out.append(("iam.allowedPolicyMemberDomains", self.member_customer(m), m))
        if op in ("storage.buckets.insert", "compute.instances.insert", "container.clusters.create") and loc:
            out.append(("gcp.resourceLocations", loc, loc))
        if op == "compute.instances.insert" and r.get("externalIp"):
            full = f"{proj}/zones/{r['zone']}/instances/{r['name']}"
            out.append(("compute.vmExternalIpAccess", full, full))
        if op == "storage.buckets.insert" and not r.get("uniformBucketLevelAccess", False):
            out.append(("storage.uniformBucketLevelAccess", True, "uniform bucket-level access off"))
        if op == "iam.serviceAccountKeys.create":
            out.append(("iam.disableServiceAccountKeyCreation", True, "creates a key"))
        return out

    OPS = {"container.clusters.create": ("container.googleapis.com/Cluster", "CREATE"),
           "container.clusters.update": ("container.googleapis.com/Cluster", "UPDATE"),
           "storage.buckets.insert": ("storage.googleapis.com/Bucket", "CREATE"),
           "compute.instances.insert": ("compute.googleapis.com/Instance", "CREATE")}

    def decide(self, case):
        proj = case["project"]
        if proj not in self.nodes:
            raise PolicyError(f"case {case.get('id')}: unknown project {proj}")
        viol, dry = [], []
        for con, val, what in self.checks_for(case):
            for is_dry, bucket in ((False, viol), (True, dry)):
                if self.ctype(con) == "boolean":
                    on, _ = self.effective(proj, con, is_dry)
                    bad = on
                else:
                    eff, _ = self.effective(proj, con, is_dry)
                    bad = val is None or not eff.permits(val)
                if bad and f"{con}" not in bucket:
                    bucket.append(con)
        rt = self.OPS.get(case["operation"])
        if rt:
            for name, c in self.custom.items():
                d = c["def"]
                if rt[0] not in d["resourceTypes"] or rt[1] not in d["methodTypes"]:
                    continue
                res = c["cond"].eval(case.get("resource", {}))
                bad = (not res) if d["actionType"] == "ALLOW" else res
                if not bad:
                    continue
                for is_dry, bucket in ((False, viol), (True, dry)):
                    on, _ = self.effective(proj, name, is_dry)
                    if on and name not in bucket:
                        bucket.append(name)
        dry = [c for c in dry if c not in viol]
        return ("DENIED" if viol else "ALLOWED"), sorted(viol), sorted(dry)


def load_model(pol_path, cc_path):
    pols = load(pol_path)
    if isinstance(pols, dict):
        pols = pols.get("policies", [])
    customs = load(cc_path) if os.path.exists(cc_path) else []
    if isinstance(customs, dict):
        customs = customs.get("customConstraints", [])
    return Model(pols, customs)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--policies", default=os.path.join(CHALLENGE, "work", "policies.json"))
    ap.add_argument("--custom", default=os.path.join(CHALLENGE, "work", "custom-constraints.json"))
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("validate")
    e = sub.add_parser("effective"); e.add_argument("node"); e.add_argument("constraint"); e.add_argument("--dry-run", action="store_true")
    c = sub.add_parser("check"); c.add_argument("cases"); c.add_argument("--only")
    a = ap.parse_args()
    try:
        m = load_model(a.policies, a.custom)
        if a.cmd == "validate":
            print(f"OK: {len(m.pol)} policies, {len(m.custom)} custom constraints")
        elif a.cmd == "effective":
            if a.node not in m.nodes:
                raise PolicyError(f"unknown node {a.node}")
            if m.ctype(a.constraint) is None:
                raise PolicyError(f"unknown constraint {a.constraint}")
            if m.ctype(a.constraint) == "boolean":
                on, src = m.effective(a.node, a.constraint, a.dry_run)
                print(f"{a.constraint} on {a.node}{' (dry run)' if a.dry_run else ''}: {'ENFORCED' if on else 'not enforced'}   [{src}]")
            else:
                eff, src = m.effective(a.node, a.constraint, a.dry_run)
                print(f"{a.constraint} on {a.node}{' (dry run)' if a.dry_run else ''}: {eff.describe()}")
                print(f"  from: {src}")
        elif a.cmd == "check":
            cases = load(a.cases)
            cases = cases.get("cases", cases) if isinstance(cases, dict) else cases
            for case in cases:
                if a.only and case["id"] != a.only:
                    continue
                d, v, dr = m.decide(case)
                extra = (f"  violates: {', '.join(v)}" if v else "") + (f"  dry-run: {', '.join(dr)}" if dr else "")
                print(f"{case['id']:5} {d:8} {case['operation']:30} {case['project']}{extra}")
    except PolicyError as e:
        print(f"INVALID: {e}", file=sys.stderr)
        sys.exit(3)
    except (FileNotFoundError, json.JSONDecodeError) as e:
        print(f"error: {e}", file=sys.stderr)
        sys.exit(3)


if __name__ == "__main__":
    main()
