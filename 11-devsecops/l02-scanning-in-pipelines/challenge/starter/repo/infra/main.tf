resource "google_storage_bucket" "exports" {
  name                        = "ledger-exports-example"
  location                    = "US"
  uniform_bucket_level_access = true
  versioning {
    enabled = true
  }
}

# Auditors download the nightly export directly.
resource "google_storage_bucket_iam_member" "auditor_read" {
  bucket = google_storage_bucket.exports.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"
}

resource "google_compute_firewall" "admin_ssh" {
  name          = "ledger-admin-ssh"
  network       = "ledger-vpc"
  source_ranges = ["0.0.0.0/0"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}
