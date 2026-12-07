#!/usr/bin/env bash
# l01 verify: the configuration in work/ meets the contract in README.md.
#   - it initialises and validates;
#   - for each valid input (the two in fixtures/ plus a hidden one) apply succeeds, every
#     output equals the expected value, the rendered file matches the inventory output,
#     and a second plan shows no changes;
#   - for each invalid input (the two in fixtures/ plus hidden ones) plan fails, and the
#     error names the attribute that is wrong.
# It works on a copy of work/ in a temporary directory, so your own state is untouched.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform
require_cmd jq
WORK="$DRILL_DIR/work"
[ -d "$WORK" ] || fail "work/ is missing. Run ./setup.sh first."

# Reuse downloaded providers between runs when a plugin cache directory exists.
_cache_base=${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}
if [ -d "$_cache_base" ]; then
    export TF_PLUGIN_CACHE_DIR="$_cache_base/course-m08-l01"
    mkdir -p "$TF_PLUGIN_CACHE_DIR"
fi
export TF_IN_AUTOMATION=1 TF_INPUT=0
tf_init() { # tf_init DIR LOG: 0 ok, 1 config problem; exits 2 when the registry is unreachable
    terraform -chdir="$1" init -input=false -no-color >"$2" 2>&1 && return 0
    if ! grep -qE 'does not have a provider named|no available releases match' "$2" \
        && grep -qE 'Failed to query available provider packages|Failed to install provider|could not connect|no such host|dial tcp|i/o timeout|TLS handshake' "$2"; then
        unrunnable "terraform init could not download providers from registry.terraform.io. Check network access: $(grep -m1 -oE '(could not connect|no such host|dial tcp|i/o timeout|TLS handshake)[^"]*' "$2")"
    fi
    return 1
}

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cfg="$tmp/cfg"; fx="$tmp/fx"; mkdir -p "$fx"
cp -a "$WORK" "$cfg"
rm -rf "$cfg/.terraform" "$cfg"/terraform.tfstate* "$cfg/rendered" "$cfg/terraform.tfstate.d"

tf_init "$cfg" "$tmp/init.log" || { tail -15 "$tmp/init.log" >&2; fail "terraform init failed in work/ (output above)."; }
terraform -chdir="$cfg" validate -no-color >"$tmp/validate.log" 2>&1 \
    || { tail -20 "$tmp/validate.log" >&2; fail "terraform validate failed (output above)."; }

cp "$DRILL_DIR"/fixtures/*.tfvars "$fx/"

# ------------------------------------------------------------ hidden inputs ----
cat >"$fx/multi.tfvars" <<'EOF'
platform = {
  name      = "core-net"
  base_cidr = "10.64.0.0/16"
  regions = {
    "us-east1"     = { index = 2 }
    "europe-west3" = { index = 10 }
    "me-central2"  = { index = 255 }
  }
  environments = {
    prod = {
      slot    = 15
      regions = ["us-east1", "europe-west3", "me-central2"]
      services = {
        gateway = { port = 8443, replicas = 10, public = true }
        billing = { port = 9090, replicas = 4 }
      }
    }
    staging = {
      slot    = 2
      regions = ["europe-west3", "us-east1"]
      services = {
        gateway = { port = 8443, public = true }
        billing = { port = 9090, public = false }
      }
    }
    qa = {
      slot     = 0
      regions  = ["me-central2"]
      services = {}
    }
  }
}
EOF

# bad NAME KEYWORD BODY: a platform with exactly one thing wrong. BODY replaces the
# environments map unless it starts with "platform", in which case it is the whole file.
bad() {
    local name=$1 body=$3
    echo "$2" >"$fx/bad-$name.kw"
    if [[ $body == platform* ]]; then
        printf '%s\n' "$body" >"$fx/bad-$name.tfvars"
    else
        printf 'platform = {\n  name = "shop"\n  base_cidr = "10.0.0.0/8"\n  regions = { "us-central1" = { index = 1 }, "europe-west1" = { index = 0 } }\n  environments = %s\n}\n' "$body" >"$fx/bad-$name.tfvars"
    fi
}
echo port >"$fx/bad-port.kw"
echo regions >"$fx/bad-region.kw"
bad name name 'platform = {
  name = "Shop"
  base_cidr = "10.0.0.0/8"
  regions = { "us-central1" = { index = 1 } }
  environments = { prod = { slot = 0, regions = ["us-central1"] } }
}'
bad prefix base_cidr 'platform = {
  name = "shop"
  base_cidr = "10.0.0.0/20"
  regions = { "us-central1" = { index = 1 } }
  environments = { prod = { slot = 0, regions = ["us-central1"] } }
}'
bad cidr base_cidr 'platform = {
  name = "shop"
  base_cidr = "ten.0.0.0/8"
  regions = { "us-central1" = { index = 1 } }
  environments = { prod = { slot = 0, regions = ["us-central1"] } }
}'
bad dupindex index 'platform = {
  name = "shop"
  base_cidr = "10.0.0.0/8"
  regions = { "us-central1" = { index = 3 }, "europe-west1" = { index = 3 } }
  environments = { prod = { slot = 0, regions = ["us-central1"] } }
}'
bad bigindex index 'platform = {
  name = "shop"
  base_cidr = "10.0.0.0/8"
  regions = { "us-central1" = { index = 256 } }
  environments = { prod = { slot = 0, regions = ["us-central1"] } }
}'
bad bigslot slot '{ prod = { slot = 16, regions = ["us-central1"] } }'
bad dupslot slot '{ prod = { slot = 2, regions = ["us-central1"] }, dev = { slot = 2, regions = ["europe-west1"] } }'
bad tworegion regions '{ prod = { slot = 0, regions = ["us-central1", "us-central1"] } }'
bad noregion regions '{ prod = { slot = 0, regions = [] } }'
bad halfreplica replicas '{ prod = { slot = 0, regions = ["us-central1"], services = { api = { port = 8080, replicas = 2.5 } } } }'
bad zeroreplica replicas '{ prod = { slot = 0, regions = ["us-central1"], services = { api = { port = 8080, replicas = 0 } } } }'
bad bigport port '{ prod = { slot = 0, regions = ["us-central1"], services = { api = { port = 70000 } } } }'
bad noport port '{ prod = { slot = 0, regions = ["us-central1"], services = { api = { replicas = 2 } } } }'

# --------------------------------------------------------- expected outputs ----
cat >"$fx/basic.want" <<'EOF'
{"instances":{"dev/us-central1/api":{"env":"dev","port":8080,"public":false,"region":"us-central1","replicas":1,"service":"api","subnet":"10.1.16.0/20"},"prod/europe-west1/api":{"env":"prod","port":8080,"public":false,"region":"europe-west1","replicas":3,"service":"api","subnet":"10.0.0.0/20"},"prod/europe-west1/web":{"env":"prod","port":8443,"public":true,"region":"europe-west1","replicas":2,"service":"web","subnet":"10.0.0.0/20"},"prod/us-central1/api":{"env":"prod","port":8080,"public":false,"region":"us-central1","replicas":3,"service":"api","subnet":"10.1.0.0/20"},"prod/us-central1/web":{"env":"prod","port":8443,"public":true,"region":"us-central1","replicas":2,"service":"web","subnet":"10.1.0.0/20"}},"inventory":"# shop inventory\n\n[dev/us-central1] 10.1.16.0/20\napi replicas=1 port=8080\n\n[prod/europe-west1] 10.0.0.0/20\napi replicas=3 port=8080\nweb replicas=2 port=8443 public\n\n[prod/us-central1] 10.1.0.0/20\napi replicas=3 port=8080\nweb replicas=2 port=8443 public\n","public_hosts":["web.europe-west1.prod.shop.example.com","web.us-central1.prod.shop.example.com"],"region_services":{"europe-west1":["api","web"],"us-central1":["api","web"]},"subnets":{"dev/us-central1":"10.1.16.0/20","prod/europe-west1":"10.0.0.0/20","prod/us-central1":"10.1.0.0/20"}}
EOF
cat >"$fx/defaults.want" <<'EOF'
{"instances":{"sandbox/asia-east1/worker":{"env":"sandbox","port":9000,"public":false,"region":"asia-east1","replicas":1,"service":"worker","subnet":"172.16.115.0/24"}},"inventory":"# lab inventory\n\n[empty/asia-east1] 172.16.116.0/24\n\n[sandbox/asia-east1] 172.16.115.0/24\nworker replicas=1 port=9000\n","public_hosts":[],"region_services":{"asia-east1":["worker"]},"subnets":{"empty/asia-east1":"172.16.116.0/24","sandbox/asia-east1":"172.16.115.0/24"}}
EOF
cat >"$fx/multi.want" <<'EOF'
{"instances":{"prod/europe-west3/billing":{"env":"prod","port":9090,"public":false,"region":"europe-west3","replicas":4,"service":"billing","subnet":"10.64.10.240/28"},"prod/europe-west3/gateway":{"env":"prod","port":8443,"public":true,"region":"europe-west3","replicas":10,"service":"gateway","subnet":"10.64.10.240/28"},"prod/me-central2/billing":{"env":"prod","port":9090,"public":false,"region":"me-central2","replicas":4,"service":"billing","subnet":"10.64.255.240/28"},"prod/me-central2/gateway":{"env":"prod","port":8443,"public":true,"region":"me-central2","replicas":10,"service":"gateway","subnet":"10.64.255.240/28"},"prod/us-east1/billing":{"env":"prod","port":9090,"public":false,"region":"us-east1","replicas":4,"service":"billing","subnet":"10.64.2.240/28"},"prod/us-east1/gateway":{"env":"prod","port":8443,"public":true,"region":"us-east1","replicas":10,"service":"gateway","subnet":"10.64.2.240/28"},"staging/europe-west3/billing":{"env":"staging","port":9090,"public":false,"region":"europe-west3","replicas":1,"service":"billing","subnet":"10.64.10.32/28"},"staging/europe-west3/gateway":{"env":"staging","port":8443,"public":true,"region":"europe-west3","replicas":1,"service":"gateway","subnet":"10.64.10.32/28"},"staging/us-east1/billing":{"env":"staging","port":9090,"public":false,"region":"us-east1","replicas":1,"service":"billing","subnet":"10.64.2.32/28"},"staging/us-east1/gateway":{"env":"staging","port":8443,"public":true,"region":"us-east1","replicas":1,"service":"gateway","subnet":"10.64.2.32/28"}},"inventory":"# core-net inventory\n\n[prod/europe-west3] 10.64.10.240/28\nbilling replicas=4 port=9090\ngateway replicas=10 port=8443 public\n\n[prod/me-central2] 10.64.255.240/28\nbilling replicas=4 port=9090\ngateway replicas=10 port=8443 public\n\n[prod/us-east1] 10.64.2.240/28\nbilling replicas=4 port=9090\ngateway replicas=10 port=8443 public\n\n[qa/me-central2] 10.64.255.0/28\n\n[staging/europe-west3] 10.64.10.32/28\nbilling replicas=1 port=9090\ngateway replicas=1 port=8443 public\n\n[staging/us-east1] 10.64.2.32/28\nbilling replicas=1 port=9090\ngateway replicas=1 port=8443 public\n","public_hosts":["gateway.europe-west3.prod.core-net.example.com","gateway.europe-west3.staging.core-net.example.com","gateway.me-central2.prod.core-net.example.com","gateway.us-east1.prod.core-net.example.com","gateway.us-east1.staging.core-net.example.com"],"region_services":{"europe-west3":["billing","gateway"],"me-central2":["billing","gateway"],"us-east1":["billing","gateway"]},"subnets":{"prod/europe-west3":"10.64.10.240/28","prod/me-central2":"10.64.255.240/28","prod/us-east1":"10.64.2.240/28","qa/me-central2":"10.64.255.0/28","staging/europe-west3":"10.64.10.32/28","staging/us-east1":"10.64.2.32/28"}}
EOF

# ------------------------------------------------------------ valid inputs ----
label() { case $1 in multi) echo "hidden input 'multi'";; *) echo "fixtures/$1.tfvars";; esac; }
for f in basic defaults multi; do
    what=$(label "$f")
    rm -rf "$cfg"/terraform.tfstate* "$cfg/rendered"
    terraform -chdir="$cfg" apply -auto-approve -input=false -no-color -var-file="$fx/$f.tfvars" >"$tmp/apply.log" 2>&1 \
        || { tail -25 "$tmp/apply.log" >&2; fail "apply with $what failed (output above). Valid input must apply."; }
    terraform -chdir="$cfg" output -json >"$tmp/out.json" 2>/dev/null || fail "terraform output -json failed after applying $what."
    for o in instances subnets region_services public_hosts inventory; do
        got=$(jq -cS --arg o "$o" '.[$o].value // "__missing__"' "$tmp/out.json")
        want=$(jq -cS --arg o "$o" '.[$o]' "$fx/$f.want")
        if [ "$got" = '"__missing__"' ]; then fail "output '$o' does not exist (input: $what)."; fi
        if [ "$got" != "$want" ]; then
            info "input: $what, output: $o"
            info "want: $want"
            info "got:  $got"
            fail "output '$o' is not what the contract asks for."
        fi
    done
    rendered="$cfg/rendered/inventory.ini"
    [ -f "$rendered" ] || fail "applying $what did not write rendered/inventory.ini in the configuration directory."
    want_file=$(jq -j '.inventory' "$fx/$f.want"; printf x); want_file=${want_file%x}
    got_file=$(cat "$rendered"; printf x); got_file=${got_file%x}
    [ "$got_file" = "$want_file" ] || fail "rendered/inventory.ini does not match the expected inventory (input: $what)."
    terraform -chdir="$cfg" plan -input=false -no-color -detailed-exitcode -var-file="$fx/$f.tfvars" >"$tmp/replan.log" 2>&1
    rc=$?
    [ $rc -eq 0 ] || { grep -E '^  #|Plan:' "$tmp/replan.log" | head -10 >&2; fail "a second plan with $what is not clean (exit $rc). The configuration must converge."; }
    info "ok: $what"
done

# ---------------------------------------------------------- invalid inputs ----
rm -rf "$cfg"/terraform.tfstate* "$cfg/rendered"
for kw in "$fx"/bad-*.kw; do
    name=$(basename "$kw" .kw); keyword=$(cat "$kw")
    case $name in bad-port|bad-region) what="fixtures/$name.tfvars";; *) what="hidden input '$name'";; esac
    if terraform -chdir="$cfg" plan -input=false -no-color -var-file="$fx/$name.tfvars" >"$tmp/bad.log" 2>&1; then
        fail "plan with $what succeeded, but that input is invalid (it should be rejected because of '$keyword')."
    fi
    # Keep only the human message lines: drop the indented source snippet and headers.
    msg=$(grep -vE '^[[:space:]]|^Error:|^This was checked|^$' "$tmp/bad.log")
    grep -qE 'Invalid value for (input )?variable' "$tmp/bad.log" \
        || { tail -12 "$tmp/bad.log" >&2; fail "plan with $what failed, but not because the input variable was rejected (output above)."; }
    if ! grep -qi -- "$keyword" <<<"$msg"; then
        sed -n '1,20p' "$tmp/bad.log" >&2
        fail "plan with $what was rejected, but the error message does not mention '$keyword' (output above)."
    fi
    info "rejected: $what"
done

pass "every valid input produces the contracted outputs and file; every invalid input is rejected with a clear message"
