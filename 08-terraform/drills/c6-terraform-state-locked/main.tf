terraform {
  required_version = ">= 1.10"
  required_providers {
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

variable "release" {
  description = "Payments API release the pipeline is shipping."
  type        = string
  default     = "4.13.0"
}

resource "local_file" "release_manifest" {
  filename        = "${path.module}/out/release.txt"
  file_permission = "0644"
  content         = "payments-api ${var.release}\n"
}

resource "terraform_data" "deploy_marker" {
  input = var.release
}
