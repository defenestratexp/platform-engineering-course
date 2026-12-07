# A team's root module that uses the subnets module. setup.sh applied it, so it
# has state, standing in for the production state of everyone who uses the module.
terraform {
  required_version = ">= 1.9.0"
}

module "net" {
  source  = "../modules/subnets"
  name    = "shop"
  cidr    = "10.20.0.0/16"
  regions = ["us-east1", "europe-west1", "asia-southeast1"]
}

output "subnets" {
  value = module.net.subnets
}

output "network_name" {
  value = module.net.network_name
}
