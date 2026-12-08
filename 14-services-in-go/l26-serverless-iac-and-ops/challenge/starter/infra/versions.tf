# Provided by the course. Don't change it: verify.sh checks it.
terraform {
  required_version = ">= 1.9"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0, < 8.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region

  # Every resource that supports labels gets these.
  default_labels = {
    course = "platform-engineering"
    lesson = "m14-l26"
  }
}
