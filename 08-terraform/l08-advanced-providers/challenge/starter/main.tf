# Root module for the regional stacks. Today it deploys one region with the
# default provider configuration. See ../README.md for what it has to become.
terraform {
  required_version = ">= 1.9.0"

  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

provider "random" {}

module "stack" {
  source = "./modules/regional-stack"
  region = "us-east1"
}

output "stacks" {
  value = {
    "us-east1" = module.stack
  }
}
