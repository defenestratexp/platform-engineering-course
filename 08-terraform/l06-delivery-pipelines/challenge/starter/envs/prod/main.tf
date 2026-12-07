# The prod environment. State is local (terraform.tfstate in this directory); in real
# life this would be a gcs or s3 backend with one state per environment.
terraform {
  required_version = ">= 1.9.0"
}

variable "api_token" {
  type      = string
  sensitive = true
}

module "app" {
  source    = "../../modules/app"
  env       = "prod"
  replicas  = 4
  api_token = var.api_token
}

output "config_path" {
  value = module.app.config_path
}

output "connection_hint" {
  value = module.app.connection_hint
}
