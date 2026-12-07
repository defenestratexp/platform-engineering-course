#!/usr/bin/env bash
# Builds the starting state for c10-terraform-count-to-foreach. Idempotent.
#
# Applies the count-based config (as committed in main.tf) from a scratch copy and
# keeps its state, so state holds the five live namespaces and their passwords no
# matter what you have done to main.tf since.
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

variable "namespaces" {
  type    = list(string)
  default = ["payments-dev", "payments-prod", "search-dev", "search-prod", "ledger-prod"]
}

resource "random_password" "db" {
  count   = length(var.namespaces)
  length  = 24
  special = false
}

resource "terraform_data" "namespace" {
  count = length(var.namespaces)
  input = {
    name = var.namespaces[count.index]
  }
}
TF
terraform -chdir=.pre-refactor init -input=false >/dev/null
terraform -chdir=.pre-refactor apply -input=false -auto-approve >/dev/null

# Record each namespace's live password (hashed) and the state file itself, so
# verify.sh can tell whether a password was regenerated or the state edited.
terraform -chdir=.pre-refactor show -json | python3 -c '
import json, sys, hashlib
res = json.load(sys.stdin)["values"]["root_module"]["resources"]
names = {r["index"]: r["values"]["input"]["name"] for r in res if r["type"] == "terraform_data"}
pw = {names[r["index"]]: hashlib.sha256(r["values"]["result"].encode()).hexdigest()
      for r in res if r["type"] == "random_password"}
json.dump({"passwords": pw}, open(".drill-baseline.json", "w"))'
mv .pre-refactor/terraform.tfstate terraform.tfstate
python3 -c '
import json, hashlib
b = json.load(open(".drill-baseline.json"))
b["state_sha256"] = hashlib.sha256(open("terraform.tfstate", "rb").read()).hexdigest()
json.dump(b, open(".drill-baseline.json", "w"))'
rm -rf .pre-refactor
terraform init -input=false >/dev/null

echo
echo "State holds the five live namespaces, built with count. The ticket is in README.md."
echo "Start with: terraform plan"
