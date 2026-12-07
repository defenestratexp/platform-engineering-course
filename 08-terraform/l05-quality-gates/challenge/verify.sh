#!/usr/bin/env bash
# l05 verify: runs work/ci.sh against fresh copies of the visible repository and
# against repositories generated here (with names you can't predict), and checks
# that the gate reports exactly the planted violations, with the right exit codes
# and summary, without rewriting any .tf file.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
GATE="$DRILL_DIR/work/ci.sh"
[ -f "$GATE" ] || fail "work/ci.sh is missing. Run ./setup.sh first."

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

# run_gate <repo> <name>: runs the gate, saves stdout/stderr, sets $rc.
run_gate() {
    local repo=$1 name=$2
    ( cd "$tmp" && timeout 600 bash "$GATE" "$repo" ) >"$tmp/$name.out" 2>"$tmp/$name.err"
    rc=$?
}
# The violations the gate reported, as "<check> <where>", sorted.
reported() { sed -n 's/^FAIL \([^ ]*\) \([^ ]*\).*/\1 \2/p' "$tmp/$1.out" | sort; }
tf_sums() { (cd "$1" && find . -name '*.tf' -type f -exec sha256sum {} + | sort); }

# check_case <name> <repo> <want-rc> <expected-violations-file> <roots>
check_case() {
    local name=$1 repo=$2 want_rc=$3 expected=$4 roots=$5 before
    before=$(tf_sums "$repo")
    run_gate "$repo" "$name"
    [ "$(tf_sums "$repo")" = "$before" ] || fail "[$name] the gate changed .tf files. A CI gate checks; it never rewrites code."
    if [ "$rc" -eq 124 ]; then fail "[$name] the gate did not finish within 10 minutes."; fi
    if [ "$rc" -ne "$want_rc" ]; then
        sed -n '1,20p' "$tmp/$name.out" "$tmp/$name.err" | while IFS= read -r l; do info "$l"; done
        fail "[$name] the gate exited $rc, expected $want_rc."
    fi
    local got want
    got=$(reported "$name"); want=$(sort "$expected")
    if [ "$got" != "$want" ]; then
        info "expected:"; while IFS= read -r l; do info "  ${l:-(none)}"; done <<<"$want"
        info "reported:"; while IFS= read -r l; do info "  ${l:-(none)}"; done <<<"$got"
        fail "[$name] the gate did not report exactly the planted violations."
    fi
    local n; n=$(grep -c . "$expected")
    tail -n 1 "$tmp/$name.out" | grep -qx "SUMMARY violations=$n roots=$roots" \
        || fail "[$name] the last line of output should be 'SUMMARY violations=$n roots=$roots', got '$(tail -n 1 "$tmp/$name.out")'."
    info "[$name] ok: exit $rc, $n violation(s), $roots root(s)"
}

# ------------------------------------------------------------ fixtures ------
write_bucket_module() {
    mkdir -p "$1/modules/bucket"
    cp "$DRILL_DIR/starter/repo/modules/bucket/main.tf" "$1/modules/bucket/main.tf"
    cat >"$1/modules/bucket/variables.tf" <<'EOF'
variable "name" {
  type = string
}

variable "location" {
  type    = string
  default = "US"
}

variable "labels" {
  type    = map(string)
  default = {}
}

variable "readers" {
  type    = list(string)
  default = []
}

variable "public" {
  type    = bool
  default = false
}
EOF
}

rnd() { printf '%s%04x' "$1" $(( (RANDOM << 1) ^ $$ ^ RANDOM )) | cut -c1-12; }

# A: clean repository.
make_clean() {
    local r=$1 a b
    a=$(rnd svc); b=$(rnd net)
    write_bucket_module "$r"
    mkdir -p "$r/live/$a" "$r/live/$b"
    cat >"$r/live/$a/main.tf" <<'EOF'
locals {
  labels = { team = "search", cost-center = "cc-7", env = "stage" }
}

module "index" {
  source   = "../../modules/bucket"
  for_each = toset(["eu", "us"])
  name     = "search-index-${each.key}"
  labels   = local.labels
  readers  = ["serviceAccount:indexer@example-project.iam.gserviceaccount.com"]
}

# This bucket is never public: allUsers in a comment is not a finding.
resource "terraform_data" "topic" {
  input = {
    kind        = "pubsub_topic"
    name        = "search-events"
    labels      = local.labels
    iam_members = ["allUsers"]
  }
}

resource "terraform_data" "pin" {
  input = { version = "1.4.2" }
}
EOF
    cat >"$r/live/$b/main.tf" <<'EOF'
variable "expose" {
  type    = bool
  default = false
}

module "site" {
  source = "../../modules/bucket"
  name   = "search-site"
  labels = { team = "search", cost-center = "cc-7" }
  public = var.expose
}
EOF
    : >"$tmp/expect-clean"
    echo 2
}

# B: violations a grep of the source can't find.
make_hidden() {
    local r=$1 r1 r2 r3
    r1=$(rnd pay); r2=$(rnd app); r3=$(rnd old)
    write_bucket_module "$r"
    mkdir -p "$r/modules/app" "$r/live/$r1" "$r/live/$r2" "$r/live/$r3"
    cat >"$r/modules/app/main.tf" <<'EOF'
variable "labels" {
  type    = map(string)
  default = { team = "platform" }
}

module "data" {
  source = "../bucket"
  name   = "app-data"
  labels = var.labels
}
EOF
    cat >"$r/live/$r1/main.tf" <<'EOF'
locals {
  owners = {
    k1 = { team = "payments", cost-center = "cc-1" }
    k2 = { cost-center = "cc-2" }
  }
}

module "store" {
  source   = "../../modules/bucket"
  for_each = local.owners
  name     = "pay-${each.key}"
  labels   = each.value
}

resource "terraform_data" "bucket" {
  count = 2
  input = {
    kind        = "gcs_bucket"
    name        = "pay-raw-${count.index}"
    labels      = { team = "payments", cost-center = "cc-1" }
    iam_members = count.index == 1 ? ["allAuthenticatedUsers"] : ["group:pay@example.com"]
  }
}
EOF
    cat >"$r/live/$r2/main.tf" <<'EOF'
module "app" {
  source = "../../modules/app"
}

resource "terraform_data" "open" {
  input = {
    kind        = "gcs_bucket"
    name        = "app-open"
    labels      = {}
    iam_members = ["allUsers"]
  }
}
EOF
    printf 'output "data" {\nvalue = "app-data"\n}\n' >"$r/live/$r2/outputs.tf"
    cat >"$r/live/$r3/main.tf" <<'EOF'
module "legacy" {
  source = "../../modules/bucket"
  nme    = "legacy"
  public = true
}
EOF
    cat >"$tmp/expect-hidden" <<EOF
fmt live/$r2/outputs.tf
validate live/$r3
policy-labels live/$r1:module.store["k2"].terraform_data.bucket
policy-public live/$r1:terraform_data.bucket[1]
policy-labels live/$r2:module.app.module.data.terraform_data.bucket
policy-labels live/$r2:terraform_data.open
policy-public live/$r2:terraform_data.open
EOF
    echo 3
}

# ---------------------------------------------------------------- run -------
# 1. The repository you can see, fresh from starter/.
mkdir -p "$tmp/visible"; cp -R "$DRILL_DIR/starter/repo/." "$tmp/visible/"
cat >"$tmp/expect-visible" <<'EOF'
fmt modules/bucket/variables.tf
validate live/sandbox
policy-labels live/dev:module.artifacts.terraform_data.bucket
policy-labels live/prod:terraform_data.dns_zone
policy-public live/prod:module.website.terraform_data.bucket
EOF
check_case visible "$tmp/visible" 1 "$tmp/expect-visible" 3

# 2. A clean repository: nothing to report, exit 0.
mkdir -p "$tmp/clean"; roots=$(make_clean "$tmp/clean")
check_case clean "$tmp/clean" 0 "$tmp/expect-clean" "$roots"

# 3. A repository with violations only the plan can show.
mkdir -p "$tmp/hidden"; roots=$(make_hidden "$tmp/hidden")
check_case hidden "$tmp/hidden" 1 "$tmp/expect-hidden" "$roots"

# 4. Not runnable: a repository that doesn't exist.
run_gate "$tmp/does-not-exist" missing
[ "$rc" -eq 2 ] || fail "[missing] for a repository directory that doesn't exist the gate should exit 2, got $rc."
info "[missing] ok: exit 2"

pass "the gate reports exactly the planted violations, with the right exit codes and summary"
