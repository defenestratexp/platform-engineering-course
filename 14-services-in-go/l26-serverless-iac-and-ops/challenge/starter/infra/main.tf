# First draft of the orders push pipeline. It deploys, and messages arrive. The review
# hasn't happened yet: that's your job. See ../../README.md for what it must meet.

resource "google_pubsub_topic" "orders" {
  name = "orders"
}

resource "google_cloud_run_v2_service" "pushsvc" {
  name     = "pushsvc"
  location = var.region
  ingress  = "INGRESS_TRAFFIC_ALL"

  template {
    containers {
      image = var.image
      env {
        name  = "DOWNSTREAM_URL"
        value = var.downstream_url
      }
    }
  }
}

# Pub/Sub couldn't call the service, so: let anyone call it.
resource "google_cloud_run_v2_service_iam_member" "anyone" {
  name     = google_cloud_run_v2_service.pushsvc.name
  location = google_cloud_run_v2_service.pushsvc.location
  role     = "roles/run.invoker"
  member   = "allUsers"
}

# The service runs as the default compute service account. It needed "some" access.
resource "google_project_iam_member" "pushsvc_access" {
  project = "example-orders-prod"
  role    = "roles/editor"
  member  = "serviceAccount:${var.project_number}-compute@developer.gserviceaccount.com"
}

resource "google_pubsub_subscription" "push" {
  name  = "orders-push"
  topic = google_pubsub_topic.orders.id

  push_config {
    push_endpoint = google_cloud_run_v2_service.pushsvc.uri
  }
}
