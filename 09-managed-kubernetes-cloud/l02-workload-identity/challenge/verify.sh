#!/usr/bin/env bash
# l02 verify: grades work/answers.txt. For each scenario it checks the failing
# link (one code) and the fix command. The command is parsed into a canonical
# form (flag order, quoting and --flag=value vs --flag value don't matter), and
# fix documents referenced with file:// are read and normalised. Only salted
# SHA-256 digests of the expected answers are stored, and only per-platform
# counts are reported: work each scenario out, don't search for it.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd python3

ANSWERS="$DRILL_DIR/work/answers.txt"
[ -f "$ANSWERS" ] || fail "work/answers.txt is missing. Run ./setup.sh first."

EXPECTED='
G01 L 4c7d6ff54e0f490d9c78ad6290d8fe466efe3b18e1ef7a682f56e4cc3765babe
G01 F b16007b0378c3f5fcd63959c3a23f20c8c7e91d23a38a8bd7b5c935d02cd826c
G02 L c132f5c92d6229af6140a15617b8be4e1d383da252994cdba1307941f732bb54
G02 F 82714f91eb180c69079f5046ef6b697dedbdce890eecf77f64c1b4c1068738b6
G03 L f7f6fd0b57750f6ea26b198a3c22052054b059dbb358edc97d1124f061dfe444
G03 F fc4b55bdd1f17bc120868b1774c847ada220244f56efb4368c6c0d5da547fafd
G04 L 39a7707c633923b57e372bd40312298b935f7f62beada85523084731196cc180
G04 F 22363b6fb26967647f189b351050000e11b4b88429f9d22f410a7033aa447de5
G05 L adb3d778ba5bee04de149cf4d47cb2f9c2741386ba63592bad3d6b2e4d183810
G05 F c9e9f9898ab6cb5253c3ad98f84654a875120a7b4ac738781f401a4474abd019
G06 L 62036f4287831f734b8df2a9577dece3c8b5985aad2b3eb623bc18be81fe7d96
G06 F 5b60e38a29f6b91d0b5ddb7cada669d1d3e202b10d245951ca9d86f89d693495
G07 L 824997cd21ac04b7437fd74b31eeb44f7684cbe73c0b2009d7e5a1e3101fec40
G07 F 9c0b11e2f0077fe4210cee557bf9797dd14c1dfab47c6ac04df9648adefc8623
G08 L fa512eb432eb0c3d20386fd4c4bc625f659a4f2c6cb8d170dbda41851a8e8a0c
G08 F c8ec94cc164681b429686bb52e2532777467504a213f293370224e1b155be2a6
G09 L 8c33bc537d17b78a5e0b497abb522c09855164e07ccfbe3fba4e6f6ccb777956
G09 F eb408e5e80799d8e916314e1b6bb0542bf1d0bee00fb8a36a92dbf2f2cb57b6f
G10 L 539f80146d613e16da749eadee5601178d2e22838e61d536a031ee0e4dd42bd3
G10 F 662a7186bd2c0e02d2304842ceca090d59e6f63c52176a0defc2db32895e983d
G11 L 0ccb5d6cabbbb42a9f7a9b0d84b732629550f1893ef13597553188dd89c55001
G11 F 13fab547ef659421359976096524357c09b1bf20c24efd62c7e59b5b5459037e
G12 L 06eac480ab98a694cb02239256d18709678395163dbfaf7ae1335a3c44122d1c
G12 F a399c07d9eb799a186b2314fa3ecf2916f611a8dcdd7e609f98c02fa9a4fde31
E01 L da279af6be34e14589f1f2c97cb91d768a436a6259b32676b6c04783e03e9f6e
E01 F 7523ea85e4ba8c7040c9c3d0a6ca70a980fcdcf068c1c5c642d7aa832166d43c
E02 L cfcc3f2df709aaf09660a920a5d031ad697566a71508b0ab13e04b2a5c800aa1
E02 F b7fd682afd651fe33a273fb8a9b6e2287c1bea8605fc0cd7077f86cf7ce8e87c
E02 F 9b924467effa4ca09d7da8ee6910fe50b15d0909da4a1c4b0c89b02293a21310
E03 L 624367acd4aaf189f3fc91e35338a0055f0d3d160e2b9b4c539cadd9c71698c1
E03 F dcb32885465b39d2bf1c50547be18f5d5fe3b96f69c0f393090c69126f63f9d6
E04 L b28abd3dc120f8887bbce5bc274c3bcd6aa7b0bf5e4d333a08e9195b4e27e48b
E04 F 42dce516fac16b986c24ec03012a6d28480deea0383e59201f83128463e18e59
E05 L d977c9f42a40365a9c74e9409357a0a3de85ee2ed631c479573c2c2bfd41b751
E05 F dc5f95dbbd73227d5b199fb4a3cd2b57c947fc8d9bc345cdb0f15f70c0f052a4
E06 L 90efa93e1abd32c6dee3bdcd6ec38a87dea14d8c32cab1f56bac0e4fa9adbf7b
E06 F 56b2255823d42df46d2b5cba5ac5f9310869ce7504e2f21df180950ef75f85d5
E07 L ad228fbd90bdc9adc300d28a3192526258b77a895131aa2e9e37da2fc4bf50f0
E07 F edf28c2c447a3643b2a1d8a076d304af1e36f944ecc60efbd0823a3587ff9032
'
export EXPECTED
python3 - "$DRILL_DIR" "$ANSWERS" <<'PY'
import hashlib, json, os, shlex, sys

SALT = "m09-l02"
root, answers_path = sys.argv[1], sys.argv[2]
GKE = {"WORKLOAD_POOL_DISABLED", "NODE_POOL_METADATA", "POD_SERVICE_ACCOUNT", "KSA_ANNOTATION",
       "GSA_TRUST", "WRONG_PRINCIPAL", "WRONG_RESOURCE", "WRONG_ROLE", "PROPAGATION"}
EKS = {"POD_NOT_RESTARTED", "OIDC_PROVIDER", "POD_IDENTITY_ASSOCIATION", "POD_IDENTITY_AGENT",
       "TRUST_POLICY", "ROLE_PERMISSIONS"}
BOOL_FLAGS = {"--overwrite", "--approve", "--quiet", "-q"}


class Bad(Exception):
    pass


def parse(tokens):
    """Split argv into positionals and flags. --a=b and --a b are the same."""
    pos, flags, i = [], {}, 0
    while i < len(tokens):
        t = tokens[i]
        if t.startswith("-") and t != "-":
            if "=" in t:
                k, v = t.split("=", 1)
            elif t in BOOL_FLAGS:
                k, v = t, "true"
            else:
                if i + 1 >= len(tokens):
                    raise Bad(f"flag {t} has no value")
                k, v = t, tokens[i + 1]
                i += 1
            flags[k] = v
        else:
            pos.append(t)
        i += 1
    return pos, flags


def flag(flags, *names, required=True):
    for n in names:
        if n in flags:
            return flags[n]
    if required:
        raise Bad(f"missing {names[0]}")
    return None


def load_doc(ref):
    if not ref.startswith("file://"):
        raise Bad("policy documents must be given as file://PATH")
    p = ref[len("file://"):]
    if not os.path.isabs(p):
        p = os.path.join(root, p)
    try:
        with open(p) as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        raise Bad(f"cannot read {ref}: {e}")


def lst(x):
    return x if isinstance(x, list) else [x]


def canon_trust(doc):
    parts = []
    for st in lst(doc.get("Statement", [])):
        if st.get("Effect") != "Allow":
            continue
        acts = ",".join(sorted(lst(st.get("Action", []))))
        pr = st.get("Principal", {})
        conds = []
        for op, kv in sorted((st.get("Condition") or {}).items()):
            for k, v in sorted(kv.items()):
                conds.append(f"{op}:{k}={','.join(sorted(lst(v)))}")
        who = ";".join(f"{k}={','.join(sorted(lst(v)))}" for k, v in sorted(pr.items())) if isinstance(pr, dict) else str(pr)
        parts.append(f"{who}|{acts}|{'&'.join(conds)}")
    return " || ".join(sorted(parts))


def wild(pattern, value):
    import fnmatch
    return fnmatch.fnmatchcase(value, pattern.replace("[", "[[]"))


def canon_role_policy(doc, sid):
    t = json.load(open(os.path.join(root, "scenarios", sid, "ticket.json")))
    obj = f"arn:aws:s3:::{t['request']['bucket']}/{t['request']['object']}"
    allowed, broad = False, False
    for st in lst(doc.get("Statement", [])):
        acts, res = lst(st.get("Action", [])), lst(st.get("Resource", []))
        if any(a in ("*", "s3:*") for a in acts) or "*" in res or "NotAction" in st or "NotResource" in st:
            broad = True
        if st.get("Effect") == "Allow" and not st.get("Condition") \
                and any(wild(a, "s3:GetObject") for a in acts) and any(wild(r, obj) for r in res):
            allowed = True
    return "ok" if allowed and not broad else ("too-broad" if broad else "denied")


def canon(cmd, sid):
    if cmd.strip() == "none":
        return "none"
    try:
        tok = shlex.split(cmd)
    except ValueError as e:
        raise Bad(f"cannot split the command: {e}")
    if not tok:
        raise Bad("no fix command")
    tool = tok[0]
    pos, fl = parse(tok[1:])
    if tool == "gcloud":
        if pos[:3] == ["storage", "buckets", "add-iam-policy-binding"] and len(pos) == 4:
            return f"bucket-binding|{pos[3].removeprefix('gs://').rstrip('/')}|{flag(fl, '--member')}|{flag(fl, '--role')}"
        if pos[:3] == ["iam", "service-accounts", "add-iam-policy-binding"] and len(pos) == 4:
            return f"sa-binding|{pos[3]}|{flag(fl, '--member')}|{flag(fl, '--role')}"
        if pos[:2] == ["projects", "add-iam-policy-binding"] and len(pos) == 3:
            return f"project-binding|{pos[2]}|{flag(fl, '--member')}|{flag(fl, '--role')}"
        if pos[:3] == ["container", "node-pools", "update"] and len(pos) == 4:
            return f"nodepool-wm|{flag(fl, '--cluster')}|{pos[3]}|{flag(fl, '--workload-metadata')}"
        if pos[:3] == ["container", "clusters", "update"] and len(pos) == 4:
            return f"cluster-wp|{pos[3]}|{flag(fl, '--workload-pool')}"
    if tool == "kubectl":
        ns = flag(fl, "-n", "--namespace", required=False) or "default"
        if pos[:1] == ["annotate"]:
            rest = pos[1:]
            if rest and "/" in rest[0]:
                kind, name = rest[0].split("/", 1); rest = rest[1:]
            elif len(rest) >= 2:
                kind, name = rest[0], rest[1]; rest = rest[2:]
            else:
                raise Bad("kubectl annotate needs a resource and a name")
            if kind not in ("sa", "serviceaccount", "serviceaccounts"):
                raise Bad("only service accounts can be annotated here")
            if len(rest) != 1 or "=" not in rest[0]:
                raise Bad("give exactly one KEY=VALUE annotation")
            return f"annotate|{ns}|{name}|{rest[0]}"
        if pos[:2] == ["set", "serviceaccount"] or pos[:2] == ["set", "sa"]:
            rest = pos[2:]
            if rest and "/" in rest[0]:
                kind, name = rest[0].split("/", 1); rest = rest[1:]
            elif len(rest) >= 2:
                kind, name = rest[0], rest[1]; rest = rest[2:]
            else:
                raise Bad("kubectl set serviceaccount needs a resource")
            if kind not in ("deployment", "deployments", "deploy") or len(rest) != 1:
                raise Bad("expected: kubectl set serviceaccount deployment/NAME KSA")
            return f"deploy-sa|{ns}|{name}|{rest[0]}"
        if pos[:1] == ["patch"]:
            rest = pos[1:]
            if rest and "/" in rest[0]:
                kind, name = rest[0].split("/", 1)
            elif len(rest) >= 2:
                kind, name = rest[0], rest[1]
            else:
                raise Bad("kubectl patch needs a resource")
            if kind not in ("deployment", "deployments", "deploy"):
                raise Bad("only deployments can be patched here")
            try:
                body = json.loads(flag(fl, "-p", "--patch"))
                sa = body["spec"]["template"]["spec"]["serviceAccountName"]
            except (ValueError, KeyError, TypeError):
                raise Bad("patch must be JSON setting spec.template.spec.serviceAccountName")
            return f"deploy-sa|{ns}|{name}|{sa}"
        if pos[:2] == ["rollout", "restart"]:
            rest = pos[2:]
            if rest and "/" in rest[0]:
                kind, name = rest[0].split("/", 1)
            elif len(rest) >= 2:
                kind, name = rest[0], rest[1]
            else:
                raise Bad("kubectl rollout restart needs a resource")
            if kind not in ("deployment", "deployments", "deploy"):
                raise Bad("restart a deployment")
            return f"restart|{ns}|{name}"
    if tool == "aws":
        if pos[:2] == ["iam", "update-assume-role-policy"]:
            return f"trust|{flag(fl, '--role-name')}|{canon_trust(load_doc(flag(fl, '--policy-document')))}"
        if pos[:2] == ["iam", "put-role-policy"]:
            flag(fl, "--policy-name")
            return f"rolepolicy|{flag(fl, '--role-name')}|{canon_role_policy(load_doc(flag(fl, '--policy-document')), sid)}"
        if pos[:2] == ["iam", "create-open-id-connect-provider"]:
            ids = ",".join(sorted(flag(fl, "--client-id-list").replace(",", " ").split()))
            return f"oidc|{flag(fl, '--url').rstrip('/')}|{ids}"
        if pos[:2] == ["eks", "create-addon"]:
            return f"addon|{flag(fl, '--cluster-name')}|{flag(fl, '--addon-name')}"
        if pos[:2] == ["eks", "create-pod-identity-association"]:
            return (f"pia|{flag(fl, '--cluster-name')}|{flag(fl, '--namespace')}|"
                    f"{flag(fl, '--service-account')}|{flag(fl, '--role-arn')}")
    if tool == "eksctl" and pos[:2] == ["utils", "associate-iam-oidc-provider"]:
        return f"oidc-eksctl|{flag(fl, '--cluster')}"
    raise Bad("not a supported fix command (see the grammar in README.md)")


def h(s):
    return hashlib.sha256(s.encode()).hexdigest()


want_link, want_fix = {}, {}
for line in os.environ["EXPECTED"].split("\n"):
    if not line.strip():
        continue
    sid, kind, dig = line.split()
    if kind == "L":
        want_link[sid] = dig
    else:
        want_fix.setdefault(sid, set()).add(dig)

given, problems = {}, []
for n, raw in enumerate(open(answers_path), 1):
    line = raw.strip()
    if not line or line.startswith("#"):
        continue
    parts = line.split(None, 2)
    sid = parts[0]
    if sid not in want_link:
        problems.append(f"line {n}: unknown scenario '{sid}'")
        continue
    if sid in given:
        problems.append(f"{sid} is answered more than once")
        continue
    given[sid] = (parts[1] if len(parts) > 1 else "", parts[2] if len(parts) > 2 else "")

missing = [s for s in want_link if s not in given or not given[s][0]]
if missing:
    problems.append("no answer yet for: " + " ".join(missing))

score = {"G": [0, 0, 0], "E": [0, 0, 0]}   # scenarios, wrong links, wrong fixes
for sid in want_link:
    score[sid[0]][0] += 1
    if sid not in given or not given[sid][0]:
        continue
    code, cmd = given[sid]
    codes = GKE if sid.startswith("G") else EKS
    if code not in codes:
        problems.append(f"{sid}: '{code}' is not a {'GKE' if sid.startswith('G') else 'EKS'} link code")
        continue
    if h(f"{SALT}:{sid}:link:{code}") != want_link[sid]:
        score[sid[0]][1] += 1
    if not cmd:
        problems.append(f"{sid}: no fix command")
        continue
    try:
        c = canon(cmd, sid)
    except Bad as e:
        problems.append(f"{sid}: {e}")
        continue
    if h(f"{SALT}:{sid}:fix:{c}") not in want_fix.get(sid, set()):
        score[sid[0]][2] += 1

for p in problems:
    print("  " + p)
gn, gl, gf = score["G"]; en, el, ef = score["E"]
print(f"  GKE: {gl} of {gn} links wrong, {gf} fixes wrong")
print(f"  EKS: {el} of {en} links wrong, {ef} fixes wrong")
sys.exit(0 if not problems and gl + gf + el + ef == 0 else 1)
PY
rc=$?
[ $rc -eq 0 ] && pass "all $(grep -c ' L ' <<<"$EXPECTED") scenarios: right link, right fix"
fail "not all scenarios are diagnosed and fixed correctly. Re-walk the chain for the ones you're least sure of."
