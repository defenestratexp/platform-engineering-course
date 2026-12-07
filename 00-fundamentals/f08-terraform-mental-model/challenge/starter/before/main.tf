# The configuration as it was before the refactor. setup.sh applies this once to
# create the state you start from. You don't edit this file.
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
  type    = list(string)
  default = ["api", "web", "worker"]
}

# A random instance suffix per service. Other teams have these suffixes in their
# dashboards and alert rules, so they must never change.
resource "random_id" "suffix" {
  count       = length(var.services)
  byte_length = 4
  keepers = {
    service = var.services[count.index]
  }
}

resource "local_file" "config" {
  count           = length(var.services)
  filename        = "${path.module}/out/${var.services[count.index]}.conf"
  file_permission = "0644"
  content         = <<-EOT
    service=${var.services[count.index]}
    instance=${var.services[count.index]}-${random_id.suffix[count.index].hex}
  EOT
}

resource "random_password" "db" {
  length  = 24
  special = false
}

# Records which password version the database was bootstrapped with, without
# storing the password itself in this resource.
resource "terraform_data" "db_bootstrap" {
  input = {
    user          = "app"
    password_hash = sha256(random_password.db.result)
  }
}

output "instances" {
  value = [for f in local_file.config : f.filename]
}
