# Provided. You may add providers from the allowed list (local, random, null), pinned
# like this one, but you don't need to.
terraform {
  required_version = ">= 1.9.0"

  required_providers {
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}
