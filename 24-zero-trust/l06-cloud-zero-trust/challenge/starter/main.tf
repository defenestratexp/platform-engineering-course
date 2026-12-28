# The wiki platform, as lifted from the data centre: it worked there because everything sat
# behind the office network and the VPN. Bring it up to the contract in README.md.

# ---------------------------------------------------------------- people -> the wiki ----

# Who counts as "on a trusted device".
resource "google_access_context_manager_access_level" "corp_device" {
  parent = "accessPolicies/${var.access_policy_id}"
  name   = "accessPolicies/${var.access_policy_id}/accessLevels/corp_device"
  title  = "corp_device"
  basic {
    conditions {
      # the office and VPN egress ranges
      ip_subnetworks = ["10.0.0.0/8", "192.168.0.0/16"]
    }
  }
}

# Who may get through IAP to the wiki's backend service.
resource "google_iap_web_backend_service_iam_member" "wiki_users" {
  project             = var.project_id
  web_backend_service = "wiki-backend"
  role                = "roles/iap.httpsResourceAccessor"
  member              = "domain:example.com"
}

# SSH to the nodes for debugging.
resource "google_compute_firewall" "ssh" {
  project       = var.project_id
  name          = "allow-ssh-debug"
  network       = "apps-vpc"
  direction     = "INGRESS"
  source_ranges = ["0.0.0.0/0"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# ------------------------------------------------------------ workloads -> data ----

resource "google_service_account" "nodes" {
  project    = var.project_id
  account_id = "gke-nodes"
}

resource "google_container_cluster" "apps" {
  project             = var.project_id
  name                = "apps"
  location            = var.region
  network             = "apps-vpc"
  deletion_protection = false
}

resource "google_container_node_pool" "default" {
  project    = var.project_id
  name       = "default"
  cluster    = google_container_cluster.apps.id
  location   = var.region
  node_count = 1
  node_config {
    machine_type    = "e2-standard-4"
    service_account = google_service_account.nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
  }
}

# The wiki's own identity. Its key is stored in the cluster as Secret wiki/wiki-sa-key.
resource "google_service_account" "wiki" {
  project    = var.project_id
  account_id = "wiki-app"
}

resource "google_service_account_key" "wiki" {
  service_account_id = google_service_account.wiki.name
}

resource "google_storage_bucket_iam_member" "wiki_reads_pages" {
  bucket = "${var.project_id}-wiki-pages"
  role   = "roles/storage.objectViewer"
  member = google_service_account.wiki.member
}

# Added during an outage when the key expired from the Secret "so it just works".
resource "google_storage_bucket_iam_member" "nodes_read_pages" {
  bucket = "${var.project_id}-wiki-pages"
  role   = "roles/storage.objectViewer"
  member = google_service_account.nodes.member
}

# The data project's perimeter. Rolled out in dry run to see what it would break.
resource "google_access_context_manager_service_perimeter" "data" {
  parent                    = "accessPolicies/${var.access_policy_id}"
  name                      = "accessPolicies/${var.access_policy_id}/servicePerimeters/wiki_data"
  title                     = "wiki_data"
  use_explicit_dry_run_spec = true
  spec {
    resources           = ["projects/${var.data_project_number}"]
    restricted_services = ["storage.googleapis.com"]
  }
}

# ------------------------------------------------------------- CI -> deploys ----

resource "google_iam_workload_identity_pool" "ci" {
  project                   = var.project_id
  workload_identity_pool_id = "ci-pool"
}

resource "google_iam_workload_identity_pool_provider" "github" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.ci.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }
  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account" "deployer" {
  project    = var.project_id
  account_id = "wiki-deployer"
}

resource "google_service_account_iam_member" "ci_deploys" {
  service_account_id = google_service_account.deployer.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/projects/${var.project_number}/locations/global/workloadIdentityPools/ci-pool/*"
}

# Only images CI built and attested should run.
resource "google_binary_authorization_policy" "policy" {
  project = var.project_id
  admission_whitelist_patterns {
    name_pattern = "docker.io/*"
  }
  default_admission_rule {
    evaluation_mode  = "ALWAYS_ALLOW"
    enforcement_mode = "DRYRUN_AUDIT_LOG_ONLY"
  }
}
