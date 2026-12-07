# Refactor (PR #212): services keyed by name instead of by position, so that
# removing one service doesn't shuffle the others. Also renames the database
# password resource and exposes it for the deploy job.
terraform {
  required_version = ">= 1.9"
  required_providers {
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

variable "services" {
  type    = set(string)
  default = ["api", "web", "worker"]
}

# A random instance suffix per service. Other teams have these suffixes in their
# dashboards and alert rules, so they must never change.
resource "random_id" "suffix" {
  for_each    = var.services
  byte_length = 4
  keepers = {
    service = each.key
  }
}

resource "local_file" "config" {
  for_each        = var.services
  filename        = "${path.module}/out/${each.key}.conf"
  file_permission = "0644"
  content         = <<-EOT
    service=${each.key}
    instance=${each.key}-${random_id.suffix[each.key].hex}
  EOT
}

resource "random_password" "app_db" {
  length  = 24
  special = false
}

resource "terraform_data" "db_bootstrap" {
  input = {
    user          = "app"
    password_hash = sha256(random_password.app_db.result)
  }
}

output "instances" {
  value = { for name, f in local_file.config : name => f.filename }
}

# The deploy job reads this with `terraform output -raw db_password`.
output "db_password" {
  value = nonsensitive(random_password.app_db.result)
}
