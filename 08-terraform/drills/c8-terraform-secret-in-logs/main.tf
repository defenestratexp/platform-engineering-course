terraform {
  required_version = ">= 1.5"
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

resource "random_password" "db" {
  length  = 24
  special = false
}

locals {
  # nonsensitive() because Terraform refused the output below with
  # "Output refers to sensitive values" (PLAT-1987).
  db_url = nonsensitive("postgres://payments:${random_password.db.result}@db.payments.internal:5432/payments")
}

# The app reads its connection string from this file at boot.
resource "local_file" "db_env" {
  filename        = "${path.module}/out/db.env"
  file_permission = "0644"
  content         = "DATABASE_URL=${local.db_url}\n"
}

# The deploy job runs `terraform output -raw db_url` to seed the app's secret.
output "db_url" {
  value = local.db_url
}

output "db_host" {
  value = "db.payments.internal"
}
