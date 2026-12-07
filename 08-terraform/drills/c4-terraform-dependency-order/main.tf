terraform {
  required_version = ">= 1.5"
  required_providers {
    null = {
      source  = "hashicorp/null"
      version = "~> 3.3"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.9"
    }
  }
}

variable "region" {
  type    = string
  default = "us-west-2"
}

# Works out the payments endpoint for the region and writes it to disk.
# (Stands in for a discovery script the team runs during deploys.)
resource "null_resource" "discover_endpoint" {
  triggers = {
    region = var.region
  }

  provisioner "local-exec" {
    working_dir = path.module
    command     = "mkdir -p generated && echo 'https://payments.${var.region}.internal:8443' > generated/endpoint.txt"
  }
}

data "local_file" "endpoint" {
  filename = "${path.module}/generated/endpoint.txt"
}

# The app config consumes the discovered endpoint.
resource "local_file" "app_config" {
  filename        = "${path.module}/generated/app.yaml"
  file_permission = "0644"
  content         = <<-EOT
    service: checkout
    payments_endpoint: ${trimspace(data.local_file.endpoint.content)}
  EOT
}
