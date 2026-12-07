output "network_name" {
  description = "Name of the network: the prefix plus a random suffix."
  value       = "${var.name}-${random_id.suffix.hex}"
}

output "subnets" {
  description = "CIDR of each subnet, keyed \"<region>-<tier>\"."
  value       = { for k, s in terraform_data.subnet : k => s.input.cidr }
}

output "subnet_names" {
  description = "Name of each subnet, keyed \"<region>-<tier>\"."
  value       = { for k, s in terraform_data.subnet : k => s.input.name }
}
