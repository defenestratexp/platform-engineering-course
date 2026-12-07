# One region's stack: a cluster, a bucket, and the region's record in the global
# DNS zone. In the real module these are google_container_cluster,
# google_storage_bucket and google_dns_record_set; random and local resources
# stand in for them so the module runs without a cloud account.
#
# Regional resources must be created with the provider configuration for their
# region. The DNS record lives in the shared global zone, which is managed in the
# networking project, so it must be created with the "global" provider
# configuration, whatever region the stack is for.

terraform {
  required_version = ">= 1.9.0"

  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

variable "region" {
  type        = string
  description = "Region this stack runs in, for example us-east1."
}

# Regional: the cluster.
resource "random_pet" "cluster" {
  length  = 2
  keepers = { region = var.region }
}

# Regional: the bucket.
resource "random_id" "bucket" {
  byte_length = 3
  keepers     = { region = var.region }
}

# Global: this region's record in the shared DNS zone.
resource "random_id" "dns_record" {
  byte_length = 2
  keepers     = { region = var.region }
}

# A manifest other tools read. The local provider has a single, default
# configuration; it needs no alias.
resource "local_file" "manifest" {
  filename = "${path.root}/out/${var.region}.json"
  content = jsonencode({
    region   = var.region
    cluster  = local.cluster_name
    bucket   = local.bucket_name
    dns_name = local.dns_name
  })
}

locals {
  cluster_name = "${var.region}-${random_pet.cluster.id}"
  bucket_name  = "stack-${var.region}-${random_id.bucket.hex}"
  dns_name     = "${var.region}-${random_id.dns_record.hex}.svc.example.com"
}

output "cluster_name" {
  value = local.cluster_name
}

output "bucket_name" {
  value = local.bucket_name
}

output "dns_name" {
  value = local.dns_name
}
