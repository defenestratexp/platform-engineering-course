#!/usr/bin/env bash
# Grades the Terraform in work/infra without any cloud account:
#   1. versions.tf and variables.tf must be the course's
#   2. terraform init -backend=false (needs the provider registry once; exit 2 if it is
#      unreachable), fmt -check, validate
#   3. terraform plan on a copy, with every variable set to test values, a placeholder
#      access token and outbound HTTP(S) pointed at a closed port, so the plan is built
#      from the configuration alone and nothing can reach Google Cloud
#   4. a policy check (Python, below) on `terraform show -json` of that plan: the planned
#      values and the references between resources. It checks what will be created and how
#      it is wired, never how the HCL is written.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd python3

W="$DRILL_DIR/work/infra"
[ -f "$W/main.tf" ] || fail "work/infra/main.tf is missing. Run ./setup.sh first."
for f in versions.tf variables.tf; do
    cmp -s "$DRILL_DIR/starter/infra/$f" "$W/$f" \
        || fail "work/infra/$f differs from starter/infra/$f. It's provided by the course: copy it back."
done

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# provider downloads are cached in work/ (git-ignored) so only the first run needs the registry
export TF_PLUGIN_CACHE_DIR="${TF_PLUGIN_CACHE_DIR:-$DRILL_DIR/work/.tf-plugin-cache}"
mkdir -p "$TF_PLUGIN_CACHE_DIR"
export TF_IN_AUTOMATION=1 CHECKPOINT_DISABLE=1
d="$T/copy"; mkdir -p "$d"
(cd "$W" && tar cf - --exclude=.terraform --exclude='terraform.tfstate*' --exclude='*.tfplan' --exclude=.terraform.lock.hcl .) | (cd "$d" && tar xf -)

info "terraform fmt, init -backend=false, validate"
terraform fmt -check -recursive -no-color "$d" >"$T/fmt.log" 2>&1 \
    || fail "these files are not terraform fmt-formatted: $(tr '\n' ' ' <"$T/fmt.log")"
if ! terraform -chdir="$d" init -backend=false -input=false -no-color >"$T/init.log" 2>&1; then
    grep -qiE 'registry|could not (retrieve|query)|failed to (install|query)|timeout|no such host|connection refused' "$T/init.log" \
        && unrunnable "terraform init could not download the google provider: $(grep -m1 -i error "$T/init.log")"
    sed -n '1,20p' "$T/init.log" >&2; fail "terraform init failed (output above)."
fi
terraform -chdir="$d" validate -no-color >"$T/validate.log" 2>&1 \
    || { sed -n '1,25p' "$T/validate.log" >&2; fail "terraform validate failed (output above)."; }

info "terraform plan, offline"
PROJECT=pe-verify-4242
NUMBER=314159265358
IMAGE=europe-west1-docker.pkg.dev/pe-verify-4242/orders/pushsvc:verify
cat >"$d/zz_verify_override.tf" <<'TF'
provider "google" {
  access_token = "offline-plan-no-credentials"
}
TF
if ! HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 NO_PROXY= \
     GOOGLE_APPLICATION_CREDENTIALS= GOOGLE_OAUTH_ACCESS_TOKEN= \
     terraform -chdir="$d" plan -input=false -no-color -refresh=false -lock=false \
        -var "project_id=$PROJECT" -var "project_number=$NUMBER" -var "region=europe-west1" \
        -var "image=$IMAGE" -var "downstream_url=https://records.example.net" \
        -out="$T/p.tfplan" >"$T/plan.log" 2>&1; then
    sed -n '1,25p' "$T/plan.log" >&2
    grep -q 'data\.' "$T/plan.log" && info "a data source tried to call Google Cloud: plan this configuration without data sources (it must plan offline)"
    fail "terraform plan failed (output above). The plan must work from the configuration alone."
fi
terraform -chdir="$d" show -json "$T/p.tfplan" >"$T/plan.json" || fail "terraform show -json failed."

info "policy checks on the plan"
python3 - "$T/plan.json" "$PROJECT" "$NUMBER" "$IMAGE" <<'PY'
import json, re, sys

plan = json.load(open(sys.argv[1]))
PROJECT, NUMBER, IMAGE = sys.argv[2], sys.argv[3], sys.argv[4]
AGENT = f"serviceAccount:service-{NUMBER}@gcp-sa-pubsub.iam.gserviceaccount.com"
problems = []


def bad(msg):
    problems.append(msg)


cfg = plan.get("configuration", {}).get("root_module", {})
if cfg.get("module_calls"):
    print("FAIL: keep this lab one flat root module (no module blocks): the checker reads resources from the root module only.", file=sys.stderr)
    sys.exit(1)
datas = [r["address"] for r in cfg.get("resources", []) if r.get("mode") == "data"]
if datas:
    print(f"FAIL: no data sources ({', '.join(datas)}): they call the cloud at plan time, so this plan couldn't be checked offline. Everything you need is in the variables.", file=sys.stderr)
    sys.exit(1)

planned = {r["address"]: r for r in plan.get("planned_values", {}).get("root_module", {}).get("resources", [])}
exprs = {r["address"]: r.get("expressions", {}) for r in cfg.get("resources", [])}


def of(t):
    return [a for a, r in planned.items() if r["type"] == t]


def vals(a):
    return planned[a]["values"]


def refs(x):
    """Every resource address referenced anywhere inside an expression tree."""
    out = set()
    if isinstance(x, dict):
        for r in x.get("references", []) if isinstance(x.get("references"), list) else []:
            m = re.match(r"^([a-z0-9_]+\.[A-Za-z0-9_-]+)", r)
            if m and not r.startswith(("var.", "local.", "each.", "count.", "path.", "data.")):
                out.add(m.group(1))
        for k, v in x.items():
            if k != "references":
                out |= refs(v)
    elif isinstance(x, list):
        for v in x:
            out |= refs(v)
    return out


def expr(a, *path):
    x = exprs.get(a, {})
    for p in path:
        if isinstance(x, list):
            x = x[0] if x else {}
        x = x.get(p, {}) if isinstance(x, dict) else {}
    return x


def first(v, key):
    x = v.get(key)
    return x[0] if isinstance(x, list) and x else (x if isinstance(x, dict) else None)


def secs(s):
    m = re.fullmatch(r"(\d+(?:\.\d+)?)s", str(s or ""))
    return float(m.group(1)) if m else None


sas = {vals(a).get("email"): a for a in of("google_service_account")}

# 1. projects: nothing hard-coded
for a, r in planned.items():
    p = r["values"].get("project")
    if p is not None and p != PROJECT:
        bad(f"{a} is in project {p!r}, not var.project_id. Never hard-code a project.")

# 2. IAM hygiene, everywhere
for a, r in planned.items():
    v = r["values"]
    if r["type"].endswith("_iam_policy") or r["type"].endswith("_iam_binding"):
        bad(f"{a}: authoritative IAM ({r['type']}) replaces every other grant on the resource. Use *_iam_member.")
    members = [v.get("member")] + list(v.get("members") or [])
    for m in members:
        if m in ("allUsers", "allAuthenticatedUsers"):
            bad(f"{a} grants {v.get('role')} to {m}: the service would be public.")
    if v.get("role") in ("roles/owner", "roles/editor", "roles/viewer"):
        bad(f"{a} grants the basic role {v['role']}: use the narrow predefined role the identity needs.")
    if r["type"] == "google_project_iam_member" and v.get("role") == "roles/run.invoker":
        bad(f"{a} grants roles/run.invoker on the whole project: grant it on the one service.")

# 3. the service
svcs = of("google_cloud_run_v2_service")
if len(svcs) != 1:
    bad(f"want exactly one google_cloud_run_v2_service; found {len(svcs)}.")
    svc = None
else:
    svc = svcs[0]
    v = vals(svc)
    tpl = first(v, "template") or {}
    if v.get("deletion_protection") is not False:
        bad(f"{svc}: deletion_protection must be false, or terraform destroy refuses to remove the lab.")
    ctr = (tpl.get("containers") or [{}])[0]
    if ctr.get("image") != IMAGE:
        bad(f"{svc}: the container image must come from var.image (planned {ctr.get('image')!r}).")
    run_sa = tpl.get("service_account")
    if not run_sa or run_sa not in sas:
        bad(f"{svc}: template.service_account must be a google_service_account created here (planned {run_sa!r}); "
            "without it the service runs as the default compute service account.")
    sc = first(tpl, "scaling") or {}
    if sc.get("min_instance_count") not in (None, 0):
        bad(f"{svc}: min_instance_count must be 0 (scale to zero).")
    mx = sc.get("max_instance_count")
    if not isinstance(mx, int) or not 1 <= mx <= 10:
        bad(f"{svc}: set scaling.max_instance_count between 1 and 10 to protect the records API (planned {mx!r}).")
    timeout = secs(tpl.get("timeout"))
    if timeout is None or timeout > 300:
        bad(f"{svc}: set template.timeout explicitly, at most 300s (planned {tpl.get('timeout')!r}).")

# 4. who may invoke it
invokers = [a for a in of("google_cloud_run_v2_service_iam_member")
            if vals(a).get("role") == "roles/run.invoker" and svc and svc in refs(expr(a, "name"))]
push_sa = None
if len(invokers) != 1:
    bad("want exactly one google_cloud_run_v2_service_iam_member granting roles/run.invoker on the service (its name referencing the service).")
else:
    m = vals(invokers[0]).get("member", "")
    email = m.split(":", 1)[1] if m.startswith("serviceAccount:") else None
    if email not in sas:
        bad(f"{invokers[0]}: the invoker must be a service account created here (the push identity); got {m!r}.")
    elif svc and email == (first(vals(svc), "template") or {}).get("service_account"):
        bad(f"{invokers[0]}: the push identity must be a different service account from the one the service runs as.")
    else:
        push_sa = email
for a in of("google_project_iam_member"):
    m = vals(a).get("member", "")
    if push_sa and m == f"serviceAccount:{push_sa}":
        bad(f"{a}: the push identity needs no project-level role.")
    if svc and m == f"serviceAccount:{(first(vals(svc), 'template') or {}).get('service_account')}" and vals(a).get("role") not in (
            "roles/logging.logWriter", "roles/monitoring.metricWriter", "roles/cloudtrace.agent"):
        bad(f"{a}: the runtime service account gets {vals(a).get('role')} on the whole project; it needs none to serve requests.")

# 5. topics and the push subscription
topics = set(of("google_pubsub_topic"))
subs = of("google_pubsub_subscription")
push_subs = [a for a in subs if first(vals(a), "push_config")]
if len(push_subs) != 1:
    bad(f"want exactly one push subscription; found {len(push_subs)}.")
push, dlq = None, None
if len(push_subs) == 1:
    push = push_subs[0]
    v = vals(push)
    main_t = refs(expr(push, "topic")) & topics
    if len(main_t) != 1:
        bad(f"{push}: its topic must reference a google_pubsub_topic resource.")
    pc = first(v, "push_config") or {}
    if not svc or svc not in refs(expr(push, "push_config", "push_endpoint")):
        bad(f"{push}: push_endpoint must come from the Cloud Run service's uri.")
    oidc = first(pc, "oidc_token")
    if not oidc or oidc.get("service_account_email") != push_sa or not push_sa:
        bad(f"{push}: push requests must carry an OIDC token (push_config.oidc_token) signed as the push identity, the account granted roles/run.invoker.")
    ack = v.get("ack_deadline_seconds")
    if svc and timeout is not None and (not isinstance(ack, int) or ack < timeout or ack > 600):
        bad(f"{push}: ack_deadline_seconds ({ack}) must be at least the service's request timeout ({timeout:g}s) and at most 600, "
            "or Pub/Sub redelivers messages that are still being handled.")
    dl = first(v, "dead_letter_policy")
    dl_t = refs(expr(push, "dead_letter_policy", "dead_letter_topic")) & topics
    if not dl or len(dl_t) != 1 or dl_t == main_t:
        bad(f"{push}: needs a dead_letter_policy whose dead_letter_topic references a second topic, not its own.")
    else:
        dlq = dl_t.pop()
        n = dl.get("max_delivery_attempts")
        if not isinstance(n, int) or not 5 <= n <= 10:
            bad(f"{push}: max_delivery_attempts must be between 5 and 10 (planned {n!r}).")
    rp = first(v, "retry_policy")
    lo, hi = secs((rp or {}).get("minimum_backoff")), secs((rp or {}).get("maximum_backoff"))
    if not rp or lo is None or hi is None or lo < 10 or hi > 600 or lo > hi:
        bad(f"{push}: set a retry_policy with minimum_backoff at least 10s and maximum_backoff at most 600s.")
    ex = first(v, "expiration_policy")
    if not ex or ex.get("ttl") != "":
        bad(f"{push}: set expiration_policy {{ ttl = \"\" }}; by default a subscription with no activity for 31 days is deleted.")

# 6. somewhere for dead letters to go
if dlq:
    holders = [a for a in subs if a != push and not first(vals(a), "push_config") and dlq in refs(expr(a, "topic"))]
    if not holders:
        bad(f"{dlq} has no pull subscription: messages published to a topic with no subscription are dropped, so dead letters would vanish.")
    for a in holders:
        r = secs(vals(a).get("message_retention_duration"))
        if r is None or r < 604800:
            bad(f"{a}: keep dead letters at least 7 days (message_retention_duration >= 604800s).")

    # 7. the Pub/Sub service agent can move them
    pubs = [a for a in of("google_pubsub_topic_iam_member")
            if vals(a).get("role") == "roles/pubsub.publisher" and vals(a).get("member") == AGENT and dlq in refs(expr(a, "topic"))]
    if not pubs:
        bad(f"the Pub/Sub service agent ({AGENT.replace(NUMBER, '<var.project_number>')}) needs roles/pubsub.publisher on {dlq}, "
            "or dead-lettering fails silently.")
    acks = [a for a in of("google_pubsub_subscription_iam_member")
            if vals(a).get("role") == "roles/pubsub.subscriber" and vals(a).get("member") == AGENT and push in refs(expr(a, "subscription"))]
    if not acks:
        bad(f"the Pub/Sub service agent needs roles/pubsub.subscriber on {push}, to acknowledge the messages it dead-letters.")

if problems:
    print("FAIL: the plan doesn't meet the contract:", file=sys.stderr)
    for p in problems:
        print("  - " + p, file=sys.stderr)
    sys.exit(1)
PY
[ $? -eq 0 ] || exit 1

pass "the plan wires Pub/Sub to a private, least-privilege Cloud Run service with authenticated push, a working dead-letter path and bounded scale."
