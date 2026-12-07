terraform {
  required_version = ">= 1.5"
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

# One namespace per team and environment, each with its own database password.
# The passwords are live: every app in the namespace reads its DB with one, so a
# regenerated password is an outage for that namespace.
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
