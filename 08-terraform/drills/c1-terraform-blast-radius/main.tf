terraform {
  required_version = ">= 1.5"
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.9"
    }
  }
}

# Every service gets an API signing key, and a config file that carries it.
# Clients cache these keys: a regenerated key breaks every client of that service
# until they are redeployed.
variable "services" {
  description = "Services that get a signing key and a rendered config."
  type        = list(string)
  # billing was retired in PR #388.
  default = ["auth", "catalog", "search"]
}

resource "random_id" "signing_key" {
  count       = length(var.services)
  byte_length = 16

  keepers = {
    service = var.services[count.index]
  }
}

resource "local_file" "service_config" {
  count           = length(var.services)
  filename        = "${path.module}/rendered/${var.services[count.index]}.conf"
  file_permission = "0644"
  content         = <<-EOT
    service     = ${var.services[count.index]}
    signing_key = ${random_id.signing_key[count.index].hex}
  EOT
}

output "signing_keys" {
  value = { for i, s in var.services : s => random_id.signing_key[i].hex }
}
