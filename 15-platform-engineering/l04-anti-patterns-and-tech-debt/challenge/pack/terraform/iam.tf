resource "google_service_account" "ci_pusher" {
  account_id   = "ci-pusher"
  project      = var.project_id
  display_name = "External CI: pushes images to Artifact Registry"
}

resource "google_project_iam_member" "ci_pusher_registry" {
  project = var.project_id
  role    = "roles/artifactregistry.writer"
  member  = "serviceAccount:${google_service_account.ci_pusher.email}"
}

# The external CI system has no workload identity federation yet, so it uses a key.
resource "google_service_account_key" "ci_pusher" {
  service_account_id = google_service_account.ci_pusher.name
}

output "ci_pusher_key" {
  value     = google_service_account_key.ci_pusher.private_key
  sensitive = true
}
