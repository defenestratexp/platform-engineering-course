# Weekly refresh of staging so testers see realistic orders.
resource "google_cloud_run_v2_job" "refresh_staging" {
  name     = "refresh-staging"
  project  = var.project_id
  location = "us-east4"

  template {
    template {
      service_account = "db-refresh@${var.project_id}.iam.gserviceaccount.com"
      containers {
        image = "us-east4-docker.pkg.dev/${var.project_id}/tools/sql-refresh:1.4.0"
        args = [
          "--source-instance=core",
          "--source-backup=latest",
          "--target-instance=core-staging",
          "--drop-target-first",
        ]
      }
    }
  }
}

resource "google_cloud_scheduler_job" "refresh_staging_weekly" {
  name      = "refresh-staging-weekly"
  project   = var.project_id
  region    = "us-east4"
  schedule  = "0 3 * * 0"
  time_zone = "UTC"

  http_target {
    http_method = "POST"
    uri         = "https://run.googleapis.com/v2/projects/${var.project_id}/locations/us-east4/jobs/refresh-staging:run"
    oauth_token {
      service_account_email = "db-refresh@${var.project_id}.iam.gserviceaccount.com"
    }
  }
}
