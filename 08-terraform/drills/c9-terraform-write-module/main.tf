terraform {
  required_version = ">= 1.5"
  required_providers {
    local = {
      source  = "hashicorp/local"
      version = "~> 2.9"
    }
  }
}

# The apps this platform team hosts. Adding an app is one entry here.
variable "apps" {
  description = "Apps to render a config for, keyed by app name."
  type = map(object({
    environment = string
    replicas    = optional(number, 2)
    port        = optional(number, 8080)
    labels      = optional(map(string), {})
  }))
  default = {
    checkout = { environment = "prod", replicas = 4, port = 8443, labels = { team = "payments" } }
    search   = { environment = "prod", labels = { team = "discovery", app = "spoofed" } }
    ledger   = { environment = "staging", replicas = 1 }
  }
}

# TODO: call ./modules/app_config once per entry in var.apps (see README.md).

# TODO: output "app_urls" (see README.md).
