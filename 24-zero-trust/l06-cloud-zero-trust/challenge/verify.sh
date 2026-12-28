#!/usr/bin/env bash
# l06 verify: plans work/ twice (the default variables, then a second set with a different
# project, policy, data project and CI repository, to catch hard-coded values), and checks
# the planned resources against the contract in README.md. Nothing is applied and no
# credentials are used: the provider has a fake token.
#
# It reads the plan (terraform show -json), not your HCL. The one place it evaluates an
# expression is the workload identity provider's attribute_condition, which it runs against
# a set of sample CI tokens with a small CEL evaluator (README lists what it supports).
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3
. "$DRILL_DIR/tools.sh"
need_terraform
TF=$TERRAFORM
WORK="$DRILL_DIR/work"
[ -f "$WORK/main.tf" ] || unrunnable "work/main.tf is missing. Run ./setup.sh first."

"$TF" fmt -check -recursive "$WORK" >/dev/null 2>&1 \
    || fail "terraform fmt -check fails on: $("$TF" fmt -check -recursive "$WORK" 2>&1 | tr '\n' ' '). Run terraform fmt work/."

tmp=$(mktemp -d)
trap 'rm -rf "${tmp:?}"' EXIT
export TF_IN_AUTOMATION=1 TF_PLUGIN_CACHE_DIR="$DRILL_DIR/.cache/plugins"
mkdir -p "$TF_PLUGIN_CACHE_DIR"
d="$tmp/w"; mkdir -p "$d"
(cd "$WORK" && tar cf - --exclude=.terraform --exclude='terraform.tfstate*' --exclude='*.tfplan' .) | (cd "$d" && tar xf -)
cmp -s "$d/lab.tf" "$DRILL_DIR/starter/lab.tf" \
    || fail "work/lab.tf is missing or changed. Restore it from starter/lab.tf; your changes go in other files."
if ! "$TF" -chdir="$d" init -input=false -backend=false -no-color >"$tmp/init.log" 2>&1; then
    grep -qiE 'registry|could not (retrieve|query)|failed to (install|query)|timeout|no such host' "$tmp/init.log" \
        && unrunnable "terraform init could not download the Google provider (offline?). Run ./setup.sh with network once."
    fail "terraform init failed: $(grep -m1 -A4 Error "$tmp/init.log")"
fi
"$TF" -chdir="$d" validate -no-color >"$tmp/validate.log" 2>&1 \
    || { sed -n '1,25p' "$tmp/validate.log" >&2; fail "terraform validate failed (output above)."; }

ALT=(-var project_id=example-zt-alt -var project_number=333333333333 -var data_project_number=444444444444
     -var access_policy_id=987654321 -var ci_repository=acme-corp/wiki-release)
plan() { # name args...
    local name=$1; shift
    if ! "$TF" -chdir="$d" plan -input=false -no-color -refresh=false -out="$tmp/$name.tfplan" "$@" >"$tmp/$name.log" 2>&1; then
        sed -n '1,30p' "$tmp/$name.log" >&2
        fail "terraform plan failed ($name variables; output above)."
    fi
    "$TF" -chdir="$d" show -json "$tmp/$name.tfplan" >"$tmp/$name.json"
}
plan default
plan alternative "${ALT[@]}"

python3 -I - "$tmp/default.json" "$tmp/alternative.json" <<'PY' || exit 1
import json, re, sys

VARS = {
    "default": dict(project_id="example-zt-apps", project_number="111111111111",
                    data_project_number="222222222222", access_policy_id="123456789",
                    ci_repository="example-org/wiki-deploy"),
    "alternative": dict(project_id="example-zt-alt", project_number="333333333333",
                        data_project_number="444444444444", access_policy_id="987654321",
                        ci_repository="acme-corp/wiki-release"),
}

# ---- a small CEL subset: string literals, assertion.<claim>, == != && || ! ( ),
# ---- `x in [..]`, x.startsWith(".."), x.endsWith("..")
class CelError(Exception):
    pass

TOKEN = re.compile(r'\s*(?:("(?:[^"\\]|\\.)*"|\'(?:[^\'\\]|\\.)*\')|(&&|\|\||==|!=|[()\[\],.!])|([A-Za-z_][A-Za-z0-9_]*))')

def lex(s):
    out, i = [], 0
    while s[i:].strip():
        m = TOKEN.match(s, i)
        if not m:
            raise CelError(f"can't read the condition at {s[i:i+20]!r}")
        string, op, ident = m.groups()
        if string is not None:
            out.append(("str", string[1:-1].replace('\\"', '"').replace("\\'", "'")))
        elif op is not None:
            out.append(("op", op))
        else:
            out.append(("id", ident))
        i = m.end()
    return out

def cel(expr, assertion):
    toks = lex(expr)
    pos = [0]
    def peek():
        return toks[pos[0]] if pos[0] < len(toks) else ("end", None)
    def take(kind=None, val=None):
        t = peek()
        if (kind and t[0] != kind) or (val and t[1] != val):
            raise CelError(f"expected {val or kind}, found {t[1]!r}")
        pos[0] += 1
        return t
    def primary():
        t = peek()
        if t == ("op", "("):
            take(); v = orexpr(); take("op", ")")
        elif t == ("op", "!"):
            take(); return not primary()
        elif t[0] == "str":
            take(); v = t[1]
        elif t == ("op", "["):
            take(); v = []
            while peek() != ("op", "]"):
                v.append(take("str")[1])
                if peek() == ("op", ","):
                    take()
            take("op", "]")
        elif t in (("id", "true"), ("id", "false")):
            take(); v = t[1] == "true"
        elif t == ("id", "assertion"):
            take(); take("op", "."); v = assertion.get(take("id")[1], "")
        else:
            raise CelError(f"unsupported token {t[1]!r}")
        while peek() == ("op", "."):
            take(); fn = take("id")[1]; take("op", "("); arg = take("str")[1]; take("op", ")")
            if fn == "startsWith":
                v = str(v).startswith(arg)
            elif fn == "endsWith":
                v = str(v).endswith(arg)
            else:
                raise CelError(f"unsupported function {fn}()")
        return v
    def cmp():
        v = primary()
        t = peek()
        if t in (("op", "=="), ("op", "!=")):
            take(); w = primary()
            return (v == w) if t[1] == "==" else (v != w)
        if t == ("id", "in"):
            take(); return v in primary()
        return v
    def andexpr():
        v = cmp()
        while peek() == ("op", "&&"):
            take(); w = cmp(); v = bool(v) and bool(w)
        return v
    def orexpr():
        v = andexpr()
        while peek() == ("op", "||"):
            take(); w = andexpr(); v = bool(v) or bool(w)
        return v
    v = orexpr()
    if peek()[0] != "end":
        raise CelError(f"unexpected {peek()[1]!r}")
    return bool(v)

def resources(plan):
    out = []
    def walk(mod):
        out.extend(r for r in mod.get("resources", []) if r.get("mode") == "managed")
        for c in mod.get("child_modules", []):
            walk(c)
    walk(plan["planned_values"]["root_module"])
    return out

def config_expr(plan, address):
    for r in plan.get("configuration", {}).get("root_module", {}).get("resources", []):
        if r["address"] == address:
            return r.get("expressions", {})
    return {}

def check(plan, v):
    F = []
    rs = resources(plan)
    by_type = {}
    for r in rs:
        by_type.setdefault(r["type"], []).append(r)
    def vals(t):
        return [(r["address"], r["values"]) for r in by_type.get(t, [])]
    sas = {r["address"]: r["values"] for r in by_type.get("google_service_account", [])}

    def sa_of(address, values):
        """The email of the service account an SA-level IAM member points at."""
        m = re.search(r"([^/]+@[^/]+)$", values.get("service_account_id") or "")
        if m:
            return m.group(1)
        for ref in config_expr(plan, address).get("service_account_id", {}).get("references", []):
            a = ".".join(ref.split(".")[:2])
            if a in sas:
                return sas[a].get("email")
        return None

    # 1. no public or domain-wide grants anywhere
    for r in rs:
        x = r["values"]
        for m in [x.get("member")] + list(x.get("members") or []):
            if m and (m in ("allUsers", "allAuthenticatedUsers") or m.startswith("domain:")):
                F.append(f"{r['address']} grants to '{m}': grant to a group, never to everyone or a whole domain")

    # 2. the access level: device posture, not network location
    level = f"accessPolicies/{v['access_policy_id']}/accessLevels/corp_device"
    lv = [x for a, x in vals("google_access_context_manager_access_level") if x.get("name") == level]
    if not lv:
        F.append(f"no access level named {level}")
    else:
        conds = [c for b in lv[0].get("basic") or [] for c in b.get("conditions") or []]
        if not conds:
            F.append("the corp_device access level has no basic conditions")
        for c in conds:
            if c.get("ip_subnetworks"):
                F.append(f"the corp_device access level trusts IP ranges {c['ip_subnetworks']}: a device is trusted for its posture, not its network")
            dp = (c.get("device_policy") or [None])[0]
            if not dp:
                F.append("a corp_device condition has no device_policy")
                continue
            if not dp.get("require_corp_owned"):
                F.append("corp_device must require a company-owned device (require_corp_owned)")
            if not dp.get("require_screen_lock"):
                F.append("corp_device must require a screen lock")
            if sorted(dp.get("allowed_encryption_statuses") or []) != ["ENCRYPTED"]:
                F.append(f"corp_device must allow only ENCRYPTED disks (allows {dp.get('allowed_encryption_statuses')})")

    # 3. IAP: one group, and only through the access level
    iap = [(a, x) for t in ("google_iap_web_backend_service_iam_member", "google_iap_web_backend_service_iam_binding")
           for a, x in vals(t)
           if x.get("role") == "roles/iap.httpsResourceAccessor" and x.get("web_backend_service") == "wiki-backend"]
    if not iap:
        F.append("nobody is granted roles/iap.httpsResourceAccessor on wiki-backend")
    want_expr = re.compile(r"""^\s*(["'])%s\1\s+in\s+request\.auth\.access_levels\s*$""" % re.escape(level))
    for a, x in iap:
        for m in ([x["member"]] if x.get("member") else list(x.get("members") or [])):
            if m != "group:wiki-users@example.com":
                F.append(f"{a}: IAP access for '{m}'; only group:wiki-users@example.com may use the wiki")
        cond = (x.get("condition") or [None])[0]
        if not cond or not want_expr.match(cond.get("expression") or ""):
            F.append(f"{a}: the IAP grant needs an IAM condition requiring the corp_device access level")

    # 4. firewall: SSH only through IAP TCP forwarding
    iap_ssh = False
    for a, x in vals("google_compute_firewall"):
        if (x.get("direction") or "INGRESS") != "INGRESS" or not x.get("allow"):
            continue
        src = x.get("source_ranges") or []
        if "0.0.0.0/0" in src:
            F.append(f"{a} allows ingress from 0.0.0.0/0")
        for rule in x["allow"]:
            ports = rule.get("ports") or []
            if rule.get("protocol") in ("tcp", "all") and (not ports or "22" in ports):
                if set(src) - {"35.235.240.0/20"}:
                    F.append(f"{a} allows SSH from {src}; SSH comes only through IAP TCP forwarding (35.235.240.0/20)")
                elif src:
                    iap_ssh = True
    if not iap_ssh:
        F.append("no firewall rule lets IAP TCP forwarding (35.235.240.0/20) reach tcp:22, so operators can't SSH at all")

    # 5. GKE: Workload Identity, metadata, Binary Authorization; the wiki's data
    pool = f"{v['project_id']}.svc.id.goog"
    if not by_type.get("google_container_cluster"):
        F.append("the GKE cluster is gone")
    for a, x in vals("google_container_cluster"):
        if (x.get("workload_identity_config") or [{}])[0].get("workload_pool") != pool:
            F.append(f"{a}: Workload Identity is off (workload_pool should be {pool})")
        mode = (x.get("binary_authorization") or [{}])[0].get("evaluation_mode")
        if mode != "PROJECT_SINGLETON_POLICY_ENFORCE":
            F.append(f"{a}: Binary Authorization isn't enforced on the cluster (evaluation_mode {mode})")
    node_sas = set()
    for a, x in vals("google_container_node_pool"):
        nc = (x.get("node_config") or [{}])[0]
        if (nc.get("workload_metadata_config") or [{}])[0].get("mode") != "GKE_METADATA":
            F.append(f"{a}: pods can reach the node's credentials (workload_metadata_config.mode must be GKE_METADATA)")
        if nc.get("service_account"):
            node_sas.add(nc["service_account"])
    keys = [a for a, _ in vals("google_service_account_key")]
    if keys:
        F.append(f"service account keys still exist ({', '.join(keys)}): a key is a long-lived credential that works from anywhere")
    wi_users = {}
    for a, x in vals("google_service_account_iam_member"):
        if x.get("role") == "roles/iam.workloadIdentityUser":
            wi_users.setdefault(sa_of(a, x), set()).add(x.get("member"))
    ksa = f"serviceAccount:{pool}[wiki/wiki]"
    direct = (f"principal://iam.googleapis.com/projects/{v['project_number']}/locations/global/"
              f"workloadIdentityPools/{pool}/subject/ns/wiki/sa/wiki")
    bucket = f"{v['project_id']}-wiki-pages"
    readers = [(a, x["member"]) for a, x in vals("google_storage_bucket_iam_member")
               if x.get("bucket") == bucket and x.get("role") == "roles/storage.objectViewer"]
    ok_reader = False
    for a, m in readers:
        if m == direct:
            ok_reader = True
            continue
        email = m.split(":", 1)[1] if m.startswith("serviceAccount:") else None
        if email and email in node_sas:
            F.append(f"{a}: the node service account can read {bucket}, so any pod on any node can")
        elif email and wi_users.get(email) == {ksa}:
            ok_reader = True
        elif email:
            F.append(f"{a}: {m} reads {bucket}, but the only principal that may act as it should be {ksa} (has {sorted(wi_users.get(email, set())) or 'none'})")
        else:
            F.append(f"{a}: unexpected reader {m} on {bucket}")
    if not ok_reader:
        F.append(f"the wiki (Kubernetes ServiceAccount wiki/wiki) can't read {bucket} through Workload Identity")

    # 6. VPC Service Controls: enforced, not only dry run
    want_proj = f"projects/{v['data_project_number']}"
    enforced = [x for a, x in vals("google_access_context_manager_service_perimeter")
                if any(want_proj in (s.get("resources") or []) and "storage.googleapis.com" in (s.get("restricted_services") or [])
                       for s in x.get("status") or [])]
    if not enforced:
        F.append(f"no enforced service perimeter (a status block, not only a dry-run spec) restricts storage.googleapis.com around {want_proj}")

    # 7. Workload Identity Federation for CI
    provs = [x for a, x in vals("google_iam_workload_identity_pool_provider")
             if any(o.get("issuer_uri") == "https://token.actions.githubusercontent.com" for o in x.get("oidc") or [])]
    repo = v["ci_repository"]
    owner, name = repo.split("/")
    def tok(r, ref):
        return {"repository": r, "repository_owner": r.split("/")[0], "ref": ref, "sub": f"repo:{r}:ref:{ref}"}
    tokens = [
        (True, tok(repo, "refs/heads/main")),
        (False, tok(repo, "refs/heads/try-something")),
        (False, tok(repo, "refs/pull/7/merge")),
        (False, tok(f"{owner}/other-service", "refs/heads/main")),
        (False, tok(f"{repo}-fork", "refs/heads/main")),
        (False, tok(f"someone-else/{name}", "refs/heads/main")),
    ]
    if not provs:
        F.append("no workload identity pool provider trusts GitHub's OIDC issuer")
    for p in provs:
        cond = p.get("attribute_condition")
        if not cond:
            F.append("the GitHub provider has no attribute_condition: any GitHub workflow, in anyone's repository, can exchange its token in this pool")
            continue
        try:
            for want, t in tokens:
                if cel(cond, t) != want:
                    F.append(f"the attribute_condition {'rejects' if want else 'accepts'} a token from {t['repository']} at {t['ref']}; only {repo} at refs/heads/main may deploy")
        except CelError as e:
            F.append(f"verify's CEL evaluator can't read the attribute_condition ({e}); README lists the subset it supports")
    dep = [s for s in sas.values() if s.get("account_id") == "wiki-deployer"]
    pool_prefix = f"principalSet://iam.googleapis.com/projects/{v['project_number']}/locations/global/workloadIdentityPools/"
    if not dep:
        F.append("the wiki-deployer service account is gone")
    else:
        members = wi_users.get(dep[0]["email"], set())
        if not members:
            F.append("nothing may act as wiki-deployer, so CI can't deploy")
        for m in members:
            if m.endswith("/*"):
                F.append(f"wiki-deployer may be used by every identity in the pool ({m}); narrow it to the CI repository")
            elif not (m.startswith(pool_prefix) and m.endswith(f"/attribute.repository/{repo}")):
                F.append(f"wiki-deployer is bound to '{m}'; bind the pool's principalSet for attribute.repository/{repo}")

    # 8. Binary Authorization: attested images only
    pols = [x for a, x in vals("google_binary_authorization_policy")]
    attestor = f"projects/{v['project_id']}/attestors/built-by-ci"
    if not pols:
        F.append("there's no Binary Authorization policy")
    for x in pols:
        for r in list(x.get("default_admission_rule") or []) + list(x.get("cluster_admission_rules") or []):
            if r.get("evaluation_mode") != "REQUIRE_ATTESTATION" or r.get("enforcement_mode") != "ENFORCED_BLOCK_AND_AUDIT_LOG":
                F.append(f"a Binary Authorization rule is {r.get('evaluation_mode')} / {r.get('enforcement_mode')}; every rule must be REQUIRE_ATTESTATION / ENFORCED_BLOCK_AND_AUDIT_LOG")
            elif attestor not in (r.get("require_attestations_by") or []):
                F.append(f"a Binary Authorization rule doesn't require the {attestor} attestor")
        pats = [p.get("name_pattern") for p in x.get("admission_whitelist_patterns") or []]
        if pats:
            F.append(f"Binary Authorization exempts {pats}: those images skip attestation entirely")
        if x.get("global_policy_evaluation_mode") != "ENABLE":
            F.append("global_policy_evaluation_mode must be ENABLE (Google-maintained system images then pass without an allowlist)")
    return F

for label, path in (("default", sys.argv[1]), ("alternative", sys.argv[2])):
    found = list(dict.fromkeys(check(json.load(open(path)), VARS[label])))
    if found:
        print(f"  {len(found)} problem(s) in the plan with the {label} variables:", file=sys.stderr)
        for f in found:
            print(f"    - {f}", file=sys.stderr)
        if label == "default":
            print("  (the plan with the alternative variables is checked once these are fixed)", file=sys.stderr)
        else:
            print("  (these pass with the default variables, so something is hard-coded)", file=sys.stderr)
        print("FAIL: the plan breaks the contract (above).", file=sys.stderr)
        sys.exit(1)
PY
pass "the plan meets the contract with both sets of variables"
