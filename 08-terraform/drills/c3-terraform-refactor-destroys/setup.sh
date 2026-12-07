#!/usr/bin/env bash
# Builds the broken environment for c3-terraform-refactor-destroys. Idempotent.
#
# Applies the config as it was BEFORE PR #412 (everything flat in the root
# module) and keeps that state. The working tree is the config AFTER the PR.
set -euo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$DRILL_DIR/../../../lib/drill.sh"
require_cmd terraform "Install it into ~/.local/bin from releases.hashicorp.com."
require_cmd python3
cd "$DRILL_DIR"

rm -rf .terraform terraform.tfstate terraform.tfstate.* .verify.* .drill-baseline.json .pre-refactor
mkdir .pre-refactor
cat > .pre-refactor/main.tf <<'TF'
terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

resource "random_pet" "cluster_name" {
  prefix = "payments"
  length = 2
}

resource "random_id" "bucket_suffix" {
  byte_length = 4
}

resource "random_password" "db_admin" {
  length  = 24
  special = false
}
TF
terraform -chdir=.pre-refactor init -input=false >/dev/null
terraform -chdir=.pre-refactor apply -input=false -auto-approve >/dev/null

# Record the live objects, so verify.sh can tell whether any were recreated.
terraform -chdir=.pre-refactor show -json | python3 -c '
import json, sys, hashlib
s = json.load(sys.stdin)["values"]["root_module"]["resources"]
v = {r["type"]: r["values"] for r in s}
json.dump({"bucket_suffix": v["random_id"]["hex"],
           "cluster_name": v["random_pet"]["id"],
           "db_admin_sha256": hashlib.sha256(v["random_password"]["result"].encode()).hexdigest()},
          open(".drill-baseline.json", "w"))'
mv .pre-refactor/terraform.tfstate terraform.tfstate
rm -rf .pre-refactor
terraform init -input=false >/dev/null

echo
echo "Environment up: production state is from before PR #412; the working tree"
echo "is the PR. The ticket is in README.md. Start with: terraform plan"
