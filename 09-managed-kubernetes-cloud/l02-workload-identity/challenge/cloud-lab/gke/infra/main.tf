# m09 l02 cloud lab (GKE): the smallest cluster that shows Workload Identity
# Federation for GKE, a bucket with one object, and an impersonation setup
# with ONE broken link. Find it with the method from the lesson, then fix it
# (in this Terraform, or with gcloud and then back-port it).

resource "random_id" "suffix" {
  byte_length = 3
}

locals {
  name      = "wi-lab-${random_id.suffix.hex}"
  namespace = "wi-lab"
  ksa       = "reader"
}

data "google_project" "this" {
  project_id = var.project_id
}

# Least-privilege node identity (never the Compute Engine default SA).
resource "google_service_account" "nodes" {
  account_id   = "${local.name}-nodes"
  display_name = "m09 l02 lab nodes"
}

resource "google_project_iam_member" "nodes_default" {
  project = var.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = "serviceAccount:${google_service_account.nodes.email}"
}

resource "google_container_cluster" "lab" {
  name     = local.name
  location = var.zone

  # One node pool of our own below; drop the default one.
  remove_default_node_pool = true
  initial_node_count       = 1
  deletion_protection      = false

  release_channel {
    channel = "REGULAR"
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  resource_labels = {
    course = "platform-engineering"
  }
}

resource "google_container_node_pool" "spot" {
  name       = "spot"
  cluster    = google_container_cluster.lab.id
  location   = var.zone
  node_count = 1

  node_config {
    machine_type    = var.machine_type
    spot            = true
    disk_size_gb    = 30
    disk_type       = "pd-standard"
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    labels = {
      course = "platform-engineering"
    }
  }
}

resource "google_storage_bucket" "data" {
  name                        = "${local.name}-${var.project_id}"
  location                    = var.region
  force_destroy               = true
  uniform_bucket_level_access = true
}

resource "google_storage_bucket_object" "hello" {
  bucket  = google_storage_bucket.data.name
  name    = "hello.txt"
  content = "workload identity works\n"
}

# The Google service account the workload should impersonate.
resource "google_service_account" "reader" {
  account_id   = "${local.name}-reader"
  display_name = "m09 l02 lab reader"
}

resource "google_storage_bucket_iam_member" "reader_objects" {
  bucket = google_storage_bucket.data.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.reader.email}"
}

# The GSA agreeing to be impersonated by the workload's KSA.
resource "google_service_account_iam_member" "reader_wi" {
  service_account_id = google_service_account.reader.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[default/${local.ksa}]"
}
