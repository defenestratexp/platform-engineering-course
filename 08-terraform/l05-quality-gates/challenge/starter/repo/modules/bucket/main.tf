# Stands in for google_storage_bucket plus its IAM bindings. The policy rules read
# the planned value of `input`.
resource "terraform_data" "bucket" {
  input = {
    kind        = "gcs_bucket"
    name        = var.name
    location    = var.location
    labels      = merge({ managed-by = "terraform" }, var.labels)
    iam_members = concat(var.readers, var.public ? ["allUsers"] : [])
  }
}

output "name" {
  value       = terraform_data.bucket.output.name
  description = "Bucket name."
}
