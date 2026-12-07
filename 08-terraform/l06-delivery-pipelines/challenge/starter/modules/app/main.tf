# The "app" module every environment deploys. Local files stand in for the
# cloud resources: app.conf for the service's configuration, secret.env for what
# would be a Secret Manager secret version.
terraform {
  required_version = ">= 1.9.0"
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

variable "env" {
  type        = string
  description = "Environment name."
}

variable "replicas" {
  type        = number
  description = "Number of replicas."
}

variable "api_token" {
  type        = string
  description = "Token for the upstream payments API. Supplied by CI."
  sensitive   = true
}

resource "random_password" "db" {
  length  = 24
  special = false
}

resource "local_file" "config" {
  filename        = "${path.root}/out/app.conf"
  file_permission = "0644"
  content         = <<-EOT
    env=${var.env}
    replicas=${var.replicas}
    db_host=db.${var.env}.internal.example.com
  EOT
}

resource "local_sensitive_file" "secrets" {
  filename = "${path.root}/out/secret.env"
  content  = "DB_PASSWORD=${random_password.db.result}\nAPI_TOKEN=${var.api_token}\n"
}

output "config_path" {
  value       = local_file.config.filename
  description = "Path of the rendered configuration."
}

# Added while debugging a connection problem in stage.
output "connection_hint" {
  value       = nonsensitive("postgres://app:${random_password.db.result}@db.${var.env}.internal.example.com/app")
  description = "Connection string for the app database."
}
