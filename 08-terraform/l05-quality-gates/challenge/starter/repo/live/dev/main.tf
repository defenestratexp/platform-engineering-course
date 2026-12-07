terraform {
  required_version = ">= 1.9.0"
}

locals {
  labels = {
    team        = "checkout"
    cost-center = "cc-4410"
    env         = "dev"
  }
}

module "logs" {
  source  = "../../modules/bucket"
  name    = "checkout-dev-logs"
  labels  = local.labels
  readers = ["group:checkout-oncall@example.com"]
}

module "artifacts" {
  source = "../../modules/bucket"
  name   = "checkout-dev-artifacts"
  labels = { team = "checkout", env = "dev" }
}

# Not a cloud resource: a value other stacks read. No labels needed.
resource "terraform_data" "release" {
  input = "2026.11.3"
}
