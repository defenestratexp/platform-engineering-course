terraform {
  required_version = ">= 1.5"
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

# PR #412, "Tidy-up: move storage into a module". Same resources, same
# arguments - just organised.

resource "random_pet" "cluster_name" {
  prefix = "payments"
  length = 2
}

module "storage" {
  source = "./modules/storage"
  prefix = random_pet.cluster_name.id
}

output "cluster_name" {
  value = random_pet.cluster_name.id
}

output "bucket_name" {
  value = module.storage.bucket_name
}
