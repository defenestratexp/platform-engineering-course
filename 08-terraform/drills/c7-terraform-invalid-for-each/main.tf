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

# Every service the payments platform runs. Add a line here to onboard one.
variable "services" {
  type = list(string)
  default = [
    "billing",
    "ledger",
    "payouts",
    "refunds", # PLAT-2304: onboarding refunds
  ]
}

# Each service gets a short random suffix so its config name never collides
# with an older deployment's.
resource "random_id" "suffix" {
  for_each    = toset(var.services)
  byte_length = 3
}

# Service discovery reads out/<service>-<suffix>.conf. Those names are what the
# running services were deployed with, so they must not change.
resource "local_file" "service_config" {
  for_each = toset([for s in var.services : "${s}-${random_id.suffix[s].hex}"])

  filename        = "${path.module}/out/${each.key}.conf"
  file_permission = "0644"
  content         = "service = ${split("-", each.key)[0]}\n"
}
