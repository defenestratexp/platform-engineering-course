output "project_id" {
  value = local.project_id
}

output "deployer_email" {
  value = "deployer@${local.project_id}.iam.gserviceaccount.com"
}
