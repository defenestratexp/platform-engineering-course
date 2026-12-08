terraform {
  required_version = ">= 1.9"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.40"
    }
  }
}

variable "project_id" {
  type        = string
  description = "Project that hosts Kestrel."
}

resource "google_container_cluster" "prod" {
  name     = "kestrel-prod"
  project  = var.project_id
  location = "us-east4"

  remove_default_node_pool = true
  initial_node_count       = 1

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }
  release_channel {
    channel = "REGULAR"
  }
}

resource "google_container_node_pool" "standard" {
  name     = "standard"
  project  = var.project_id
  location = "us-east4"
  cluster  = google_container_cluster.prod.name

  autoscaling {
    total_min_node_count = 6
    total_max_node_count = 30
  }
  node_config {
    machine_type = "n2-standard-8"
    workload_metadata_config {
      mode = "GKE_METADATA"
    }
  }

  # Node settings were tuned by hand in the console during the migration.
  lifecycle {
    ignore_changes = all
  }
}

resource "google_sql_database_instance" "core" {
  name             = "core"
  project          = var.project_id
  region           = "us-east4"
  database_version = "POSTGRES_16"

  settings {
    tier              = "db-custom-8-32768"
    availability_type = "REGIONAL"
    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7
    }
    ip_configuration {
      ipv4_enabled    = false
      private_network = "projects/${var.project_id}/global/networks/kestrel"
    }
  }
  deletion_protection = true
}

resource "google_sql_database_instance" "core_replica" {
  name                 = "core-replica"
  project              = var.project_id
  region               = "us-east4"
  database_version     = "POSTGRES_16"
  master_instance_name = google_sql_database_instance.core.name

  settings {
    tier = "db-custom-4-16384"
  }
}
