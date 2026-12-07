output "cluster_name" {
  value = google_container_cluster.lab.name
}

output "zone" {
  value = var.zone
}

output "bucket" {
  value = google_storage_bucket.data.name
}

output "reader_gsa" {
  value = google_service_account.reader.email
}

output "namespace" {
  value = local.namespace
}

output "ksa" {
  value = local.ksa
}

output "project_number" {
  value = data.google_project.this.number
}
