terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

variable "prefix" {
  description = "Name prefix for storage resources."
  type        = string
}

# Stands in for the bucket's globally unique suffix. A new suffix is a new,
# empty bucket.
resource "random_id" "bucket_suffix" {
  byte_length = 4
}

# Stands in for the production database admin password. A new one locks every
# service out until it is rotated everywhere.
resource "random_password" "db_admin" {
  length  = 24
  special = false
}

output "bucket_name" {
  value = "${var.prefix}-data-${random_id.bucket_suffix.hex}"
}

output "db_admin_password" {
  value     = random_password.db_admin.result
  sensitive = true
}
