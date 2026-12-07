# One root module, one state, two teams. The network team owns the first half, the app
# team the second. Every plan refreshes both halves, and both teams need write access to
# all of it.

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

# ------------------------------------------------------------------- network ----

resource "random_id" "network" {
  byte_length = 4
}

resource "terraform_data" "vpc" {
  input = {
    name = "core-${random_id.network.hex}"
    cidr = "10.0.0.0/8"
  }
}

resource "terraform_data" "subnet" {
  for_each = {
    "europe-west1" = 0
    "us-central1"  = 1
  }
  input = {
    region  = each.key
    network = terraform_data.vpc.output.name
    cidr    = cidrsubnet(terraform_data.vpc.output.cidr, 8, each.value)
  }
}

output "network_name" {
  value = terraform_data.vpc.output.name
}

output "subnet_cidrs" {
  value = { for region, s in terraform_data.subnet : region => s.output.cidr }
}

# ----------------------------------------------------------------------- app ----

resource "random_pet" "app" {
  length = 2
}

resource "random_password" "db" {
  length  = 20
  special = false
}

resource "terraform_data" "app" {
  input = {
    name    = "app-${random_pet.app.id}"
    network = terraform_data.vpc.output.name
    subnet  = terraform_data.subnet["europe-west1"].output.cidr
  }
}

resource "local_file" "app_config" {
  filename        = "${path.module}/../out/app.json"
  file_permission = "0644"
  content = jsonencode({
    name   = terraform_data.app.output.name
    subnet = terraform_data.app.output.subnet
  })
}
