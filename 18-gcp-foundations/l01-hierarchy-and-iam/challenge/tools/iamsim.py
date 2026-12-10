#!/usr/bin/env python3
"""A small, offline model of Google Cloud IAM evaluation, for the l01 challenge.

It reads the organization in model/ and a policy file (default work/policies.json) and
answers the questions Policy Troubleshooter and Policy Analyzer answer on a real org:

    iamsim.py check PRINCIPAL PERMISSION RESOURCE [--at TIME]
        Is this principal allowed this permission on this resource? Prints the decision and
        every allow binding and deny rule that matched, with where it was attached.
    iamsim.py who-can PERMISSION RESOURCE [--at TIME]
        Every known user and service account that holds the permission there.
    iamsim.py what-can PRINCIPAL [--resource NAME] [--at TIME]
        Every permission the principal holds, per resource.
    iamsim.py validate
        Checks the policy file the way the IAM API would when you set it.

PRINCIPAL is written the allow-policy way: user:a@example.com, serviceAccount:x@p.iam.gserviceaccount.com.
RESOURCE is a full name from model/org.json (a node such as projects/shop-prod, or a resource).
TIME is RFC 3339 (2026-12-10T12:00:00Z); the default is the puzzle's "now".

What it models: inheritance down organization -> folders -> project -> resource; basic,
predefined and custom roles; groups, nested groups, domain:, allUsers and
allAuthenticatedUsers; IAM Conditions (a subset of CEL: request.time, resource.name,
resource.type, resource.service, timestamp(), startsWith, endsWith, ==, !=, <, <=, >, >=,
&&, ||, !, parentheses); deny policies attached to the organization, folders and projects,
with exception principals, exception permissions and denial conditions. Deny is evaluated
first and wins. Role contents are trimmed (see model/roles.json).

What it does not model: tags and resource.matchTag(), access levels, principal access
boundaries, service agents, propagation delay, and most of the real permission catalog.
"""
import argparse
import datetime as dt
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CHALLENGE = os.path.dirname(HERE)
NOW = "2026-12-10T12:00:00Z"
ALL_PUBLIC = "principalSet://goog/public:all"


class PolicyError(Exception):
    """The policy file would be rejected by the IAM API."""


# --------------------------------------------------------------- CEL subset ----

TOKEN = re.compile(r"""\s*(?:
    (?P<str>"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')
  | (?P<op>&&|\|\||==|!=|<=|>=|<|>|!|\(|\)|,)
  | (?P<ident>[A-Za-z_][A-Za-z0-9_.]*)
)""", re.X)
ATTRS = {"request.time", "resource.name", "resource.type", "resource.service"}
METHODS = {"startsWith", "endsWith"}


def tokenize(src):
    pos, out = 0, []
    src = src.rstrip()
    while pos < len(src):
        m = TOKEN.match(src, pos)
        if not m or m.end() == pos:
            raise PolicyError(f"condition: can't parse near {src[pos:pos + 20]!r}")
        pos = m.end()
        if m.group("str"):
            out.append(("str", bytes(m.group("str")[1:-1], "utf-8").decode("unicode_escape")))
        elif m.group("op"):
            out.append(("op", m.group("op")))
        else:
            out.append(("ident", m.group("ident")))
    return out


def parse_ts(s):
    try:
        return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except ValueError:
        raise PolicyError(f"condition: {s!r} is not an RFC 3339 timestamp")


class Cond:
    """Parses once; evaluates against a context dict. Raises PolicyError on bad syntax."""

    def __init__(self, expr):
        self.expr = expr
        self.toks = tokenize(expr)
        self.i = 0
        self.ops = 0
        self.tree = self.p_or()
        if self.i != len(self.toks):
            raise PolicyError(f"condition: unexpected {self.toks[self.i][1]!r} in {expr!r}")
        if self.ops > 12:
            raise PolicyError(f"condition has {self.ops} logical operators; IAM allows at most 12")

    def peek(self):
        return self.toks[self.i] if self.i < len(self.toks) else (None, None)

    def take(self, val=None):
        t = self.peek()
        if t[0] is None or (val is not None and t[1] != val):
            raise PolicyError(f"condition: expected {val or 'more'} in {self.expr!r}")
        self.i += 1
        return t

    def p_or(self):
        n = self.p_and()
        while self.peek() == ("op", "||"):
            self.take(); self.ops += 1
            n = ("or", n, self.p_and())
        return n

    def p_and(self):
        n = self.p_not()
        while self.peek() == ("op", "&&"):
            self.take(); self.ops += 1
            n = ("and", n, self.p_not())
        return n

    def p_not(self):
        if self.peek() == ("op", "!"):
            self.take(); self.ops += 1
            return ("not", self.p_not())
        return self.p_cmp()

    def p_cmp(self):
        if self.peek() == ("op", "("):
            self.take()
            n = self.p_or()
            self.take(")")
            return n
        left = self.p_val()
        t = self.peek()
        if t[0] == "op" and t[1] in ("==", "!=", "<", "<=", ">", ">="):
            self.take()
            return ("cmp", t[1], left, self.p_val())
        if left[0] != "call":
            raise PolicyError(f"condition: {self.expr!r} has a value where a test is expected")
        return left

    def p_val(self):
        kind, v = self.take()
        if kind == "str":
            return ("lit", v)
        if kind != "ident":
            raise PolicyError(f"condition: unexpected {v!r} in {self.expr!r}")
        if v == "timestamp":
            self.take("(")
            k, s = self.take()
            if k != "str":
                raise PolicyError("condition: timestamp() takes a string")
            self.take(")")
            return ("lit", parse_ts(s))
        if v in ("true", "false"):
            return ("lit", v == "true")
        if self.peek() == ("op", "("):
            attr, _, meth = v.rpartition(".")
            if attr not in ATTRS or meth not in METHODS:
                raise PolicyError(f"condition: unsupported function {v}()")
            self.take("(")
            k, s = self.take()
            if k != "str":
                raise PolicyError(f"condition: {meth}() takes a string")
            self.take(")")
            return ("call", attr, meth, s)
        if v not in ATTRS:
            raise PolicyError(f"condition: unknown attribute {v!r} (this model knows {', '.join(sorted(ATTRS))})")
        return ("attr", v)

    def eval(self, ctx):
        return bool(self._ev(self.tree, ctx))

    def _ev(self, n, ctx):
        k = n[0]
        if k == "or":
            return self._ev(n[1], ctx) or self._ev(n[2], ctx)
        if k == "and":
            return self._ev(n[1], ctx) and self._ev(n[2], ctx)
        if k == "not":
            return not self._ev(n[1], ctx)
        if k == "lit":
            return n[1]
        if k == "attr":
            return ctx[n[1]]
        if k == "call":
            s = ctx[n[1]]
            return s.startswith(n[3]) if n[2] == "startsWith" else s.endswith(n[3])
        if k == "cmp":
            a, b = self._ev(n[2], ctx), self._ev(n[3], ctx)
            if type(a) is not type(b):
                raise PolicyError(f"condition: compares {type(a).__name__} with {type(b).__name__} in {self.expr!r}")
            return {"==": a == b, "!=": a != b, "<": a < b, "<=": a <= b, ">": a > b, ">=": a >= b}[n[1]]
        raise AssertionError(k)


# ------------------------------------------------------------------ model ----

def load_json(path):
    with open(path) as f:
        return json.load(f)


def deny_perm_to_allow(p):
    """storage.googleapis.com/objects.delete -> storage.objects.delete"""
    m = re.fullmatch(r"([a-z0-9]+)\.googleapis\.com/([A-Za-z]+)\.([A-Za-z]+)", p)
    if not m:
        raise PolicyError(f"deny policy: {p!r} is not in the v2 form SERVICE.googleapis.com/RESOURCE.VERB")
    return f"{m.group(1)}.{m.group(2)}.{m.group(3)}"


def deny_principal_to_member(p):
    """Deny policies name principals in the IAM v2 form; map them to allow-policy members."""
    if p == ALL_PUBLIC:
        return "*"
    m = re.fullmatch(r"principal://goog/subject/(.+)", p)
    if m:
        return "user:" + m.group(1)
    m = re.fullmatch(r"principalSet://goog/group/(.+)", p)
    if m:
        return "group:" + m.group(1)
    m = re.fullmatch(r"principal://iam\.googleapis\.com/projects/-/serviceAccounts/(.+)", p)
    if m:
        return "serviceAccount:" + m.group(1)
    m = re.fullmatch(r"principalSet://goog/cloudIdentityCustomerId/(.+)", p)
    if m:
        return "customer:" + m.group(1)
    raise PolicyError(f"deny policy: unsupported principal identifier {p!r}")


class Org:
    def __init__(self, policies_path):
        m = os.path.join(CHALLENGE, "model")
        org = load_json(os.path.join(m, "org.json"))
        self.dir = load_json(os.path.join(m, "directory.json"))
        rl = load_json(os.path.join(m, "roles.json"))
        self.roles = {k: set(v) for k, v in rl["roles"].items()}
        self.basic = set(rl["basic"])
        self.no_custom = set(rl["not_in_custom_roles"])
        self.org_only = set(rl["org_level_only"])
        self.known_perms = set().union(*self.roles.values())
        self.nodes = {n["name"]: n for n in org["nodes"]}
        self.resources = {r["name"]: r for r in org["resources"]}
        self.org_name = next(n for n in self.nodes if n.startswith("organizations/"))
        self.pol = load_json(policies_path) if isinstance(policies_path, str) else policies_path
        self._load_policies()

    # --- policy loading and validation (what the API would reject) ---

    def _load_policies(self):
        p = self.pol
        if not isinstance(p, dict):
            raise PolicyError("the policy file must be a JSON object with allow, deny and customRoles")
        self.custom = {}
        for r in p.get("customRoles", []) or []:
            name = r.get("name", "")
            m = re.fullmatch(r"(organizations/\d+|projects/[a-z][a-z0-9-]+)/roles/([A-Za-z0-9_.]{3,64})", name)
            if not m:
                raise PolicyError(f"custom role name {name!r} must be organizations/ID/roles/ROLE_ID or projects/PROJECT/roles/ROLE_ID")
            if m.group(1) not in self.nodes:
                raise PolicyError(f"custom role {name}: {m.group(1)} is not in this organization")
            perms = r.get("includedPermissions") or []
            if not perms:
                raise PolicyError(f"custom role {name} has no includedPermissions")
            for q in perms:
                if q not in self.known_perms:
                    raise PolicyError(f"custom role {name}: unknown permission {q!r} (this model knows the permissions in model/roles.json)")
                if q in self.no_custom:
                    raise PolicyError(f"custom role {name}: permission {q} is not supported in custom roles")
                if q in self.org_only and m.group(1).startswith("projects/"):
                    raise PolicyError(f"custom role {name}: {q} can't be used in a project-level custom role")
            self.custom[name] = set(perms)

        self.allow = {}
        for node, pol in (p.get("allow") or {}).items():
            if node not in self.nodes and node not in self.resources:
                raise PolicyError(f"allow policy attached to {node!r}, which is not a node or resource in model/org.json")
            binds = []
            has_cond = False
            for b in pol.get("bindings", []) or []:
                role = b.get("role")
                if role not in self.roles and role not in self.custom:
                    raise PolicyError(f"{node}: role {role!r} does not exist")
                if role in self.custom:
                    scope = role.split("/roles/")[0]
                    if scope.startswith("projects/") and self.project_of(node) != scope:
                        raise PolicyError(f"{node}: project-level custom role {role} can only be granted inside {scope}")
                members = b.get("members") or []
                if not members:
                    raise PolicyError(f"{node}: binding for {role} has no members")
                for mem in members:
                    self.check_member(mem, node)
                cond = None
                if b.get("condition"):
                    c = b["condition"]
                    if not c.get("title") or not c.get("expression"):
                        raise PolicyError(f"{node}: a condition needs a title and an expression")
                    cond = Cond(c["expression"])
                    has_cond = True
                binds.append({"role": role, "members": members, "cond": cond,
                              "title": (b.get("condition") or {}).get("title")})
            if has_cond and pol.get("version") != 3:
                raise PolicyError(f"{node}: the policy has conditional role bindings, so it must be set with \"version\": 3 (got {pol.get('version')!r})")
            self.allow[node] = binds

        self.deny = []
        for dp in p.get("deny") or []:
            ap = dp.get("attachmentPoint")
            if ap not in self.nodes:
                raise PolicyError(f"deny policy {dp.get('name')!r}: attachmentPoint must be the organization, a folder or a project (got {ap!r})")
            for i, rule in enumerate(dp.get("rules") or []):
                r = rule.get("denyRule") or {}
                dps = r.get("deniedPrincipals") or []
                perms = r.get("deniedPermissions") or []
                if not dps or not perms:
                    raise PolicyError(f"deny policy {dp.get('name')!r} rule {i}: needs deniedPrincipals and deniedPermissions")
                cond = None
                if r.get("denialCondition"):
                    cond = Cond(r["denialCondition"].get("expression", ""))
                self.deny.append({
                    "policy": dp.get("name") or "(unnamed)", "at": ap, "idx": i, "cond": cond,
                    "principals": [deny_principal_to_member(x) for x in dps],
                    "except_principals": [deny_principal_to_member(x) for x in r.get("exceptionPrincipals") or []],
                    "perms": {deny_perm_to_allow(x) for x in perms},
                    "except_perms": {deny_perm_to_allow(x) for x in r.get("exceptionPermissions") or []},
                })

    def check_member(self, mem, node):
        if mem in ("allUsers", "allAuthenticatedUsers"):
            return
        m = re.fullmatch(r"(user|group|serviceAccount|domain):(.+)", mem)
        if not m:
            raise PolicyError(f"{node}: member {mem!r} must start with user:, group:, serviceAccount: or domain: (or be allUsers / allAuthenticatedUsers)")
        if m.group(1) == "group" and m.group(2) not in self.dir["groups"]:
            raise PolicyError(f"{node}: group {m.group(2)} does not exist in model/directory.json")

    # --- hierarchy ---

    def project_of(self, name):
        if name in self.resources:
            return self.resources[name]["project"]
        return name if name.startswith("projects/") else None

    def ancestry(self, name):
        """The resource itself, then each parent up to the organization."""
        chain = []
        if name in self.resources:
            chain.append(name)
            name = self.resources[name]["project"]
        while name:
            chain.append(name)
            name = self.nodes[name]["parent"]
        return chain

    def rtype(self, name):
        if name in self.resources:
            return self.resources[name]["type"]
        return "cloudresourcemanager.googleapis.com/" + self.nodes[name]["type"].capitalize()

    # --- identities ---

    def identities(self, principal):
        """Every member string that matches this principal, with how it matched."""
        out = {principal: "directly"}
        frontier = [principal]
        while frontier:
            cur = frontier.pop()
            for g, members in self.dir["groups"].items():
                gm = "group:" + g
                if cur in members and gm not in out:
                    out[gm] = (out[cur] + " -> " if out[cur] != "directly" else "via ") + g
                    frontier.append(gm)
        email = principal.split(":", 1)[1]
        out["domain:" + email.rsplit("@", 1)[1]] = "via its domain"
        out["allAuthenticatedUsers"] = "as an authenticated principal"
        out["allUsers"] = "as anyone"
        if email.endswith("@example.com"):
            out["customer:C00example"] = "as a member of the example.com Cloud Identity account"
        out["*"] = "as any principal"
        return out

    def known_principals(self):
        ps = {"user:" + u for u in self.dir["users"]}
        for r in self.resources.values():
            if r["type"] == "iam.googleapis.com/ServiceAccount":
                ps.add("serviceAccount:" + r["name"].rsplit("/", 1)[1])
        return sorted(ps)

    def role_perms(self, role):
        return self.custom.get(role) or self.roles.get(role, set())

    # --- evaluation ---

    def applies(self, perm, resource):
        if resource in self.nodes:
            # project-, folder- and org-level permissions: listing, creating, policies, logs, builds
            verb = perm.rsplit(".", 1)[1]
            return (perm.split(".")[0] in ("resourcemanager", "logging", "cloudbuild")
                    or verb in ("list", "create", "getIamPolicy", "setIamPolicy"))
        svc = self.resources[resource]["type"].split(".")[0]
        return perm.split(".")[0] == svc

    def evaluate(self, principal, perm, resource, at=NOW):
        if resource not in self.nodes and resource not in self.resources:
            raise PolicyError(f"unknown resource {resource!r}")
        ids = self.identities(principal)
        ctx = {"request.time": parse_ts(at), "resource.name": resource,
               "resource.type": self.rtype(resource), "resource.service": self.rtype(resource).split("/")[0]}
        chain = self.ancestry(resource)
        denies, allows, inactive = [], [], []
        for d in self.deny:
            if d["at"] not in chain or perm not in d["perms"] or perm in d["except_perms"]:
                continue
            who = [p for p in d["principals"] if p in ids]
            if not who or any(p in ids for p in d["except_principals"]):
                continue
            if d["cond"] and not d["cond"].eval(ctx):
                inactive.append(f"deny  {d['policy']} rule {d['idx']} on {d['at']}: denialCondition is false")
                continue
            denies.append(f"deny  {d['policy']} rule {d['idx']} on {d['at']} denies {perm} to {who[0]} ({ids[who[0]]})")
        for node in chain:
            for b in self.allow.get(node, []):
                if perm not in self.role_perms(b["role"]):
                    continue
                for mem in b["members"]:
                    if mem in ids and mem != "*":
                        line = f"allow {b['role']} on {node} to {mem} ({ids[mem]})"
                        if b["cond"] is not None:
                            if b["cond"].eval(ctx):
                                allows.append(line + f" [condition '{b['title']}' true]")
                            else:
                                inactive.append(line + f" [condition '{b['title']}' false]")
                        else:
                            allows.append(line)
        decision = "DENY" if denies else ("ALLOW" if allows else "DENY")
        return decision, denies, allows, inactive


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--policies", default=os.path.join(CHALLENGE, "work", "policies.json"))
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("check"); c.add_argument("principal"); c.add_argument("permission"); c.add_argument("resource"); c.add_argument("--at", default=NOW)
    w = sub.add_parser("who-can"); w.add_argument("permission"); w.add_argument("resource"); w.add_argument("--at", default=NOW)
    x = sub.add_parser("what-can"); x.add_argument("principal"); x.add_argument("--resource"); x.add_argument("--at", default=NOW)
    sub.add_parser("validate")
    a = ap.parse_args()
    try:
        org = Org(a.policies)
        if a.cmd == "validate":
            print(f"OK: {a.policies} would be accepted ({sum(len(v) for v in org.allow.values())} bindings, {len(org.deny)} deny rules, {len(org.custom)} custom roles)")
        elif a.cmd == "check":
            if not org.applies(a.permission, a.resource):
                print(f"note: {a.permission} is not a permission on a {org.rtype(a.resource)}; check it on a resource it applies to", file=sys.stderr)
            d, denies, allows, inactive = org.evaluate(a.principal, a.permission, a.resource, a.at)
            print(f"{d}  {a.principal}  {a.permission}  {a.resource}  at {a.at}")
            for line in denies + allows:
                print("  " + line)
            for line in inactive:
                print("  (not applied) " + line)
            if not denies and not allows:
                print("  no binding on the resource or any ancestor grants it")
        elif a.cmd == "who-can":
            for p in org.known_principals():
                d, *_ = org.evaluate(p, a.permission, a.resource, a.at)
                if d == "ALLOW":
                    print(p)
        elif a.cmd == "what-can":
            targets = [a.resource] if a.resource else list(org.nodes) + list(org.resources)
            for r in targets:
                perms = sorted(q for q in org.known_perms | set().union(*org.custom.values() or [set()])
                               if org.applies(q, r) and org.evaluate(a.principal, q, r, a.at)[0] == "ALLOW")
                if perms:
                    print(r)
                    for q in perms:
                        print("    " + q)
    except PolicyError as e:
        print(f"INVALID: {e}", file=sys.stderr)
        sys.exit(3)
    except FileNotFoundError as e:
        print(f"error: {e}", file=sys.stderr)
        sys.exit(3)


if __name__ == "__main__":
    main()
