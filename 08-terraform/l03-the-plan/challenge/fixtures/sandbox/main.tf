# A small stand-in estate. terraform_data instances carry GCP-style labels in their input;
# the random_* resources carry the same marker in their keepers. Nothing leaves this machine.

terraform {
  required_version = ">= 1.9.0"

  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

variable "items" {
  description = "Named items, keyed by name."
  type = map(object({
    value     = string
    protected = optional(bool, false)
  }))
}

variable "db_password_length" {
  type    = number
  default = 24
}

variable "token_rotation" {
  type    = string
  default = "1"
}

variable "workers" {
  type    = number
  default = 0
}

resource "terraform_data" "item" {
  for_each = var.items
  input = {
    value = each.value.value
    labels = {
      protected = tostring(each.value.protected)
      team      = "core"
    }
  }
}

resource "random_password" "db" {
  length  = var.db_password_length
  special = false
  keepers = {
    protected = "false"
  }
}

resource "random_id" "token" {
  byte_length = 8
  keepers = {
    protected = "true"
    rotation  = var.token_rotation
  }
}

resource "terraform_data" "worker" {
  count = var.workers
  input = "worker-${count.index}"
}
