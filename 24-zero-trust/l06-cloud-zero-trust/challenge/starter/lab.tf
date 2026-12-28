# Lab plumbing: don't edit this file.
#
# The provider gets a fake access token, so `terraform plan` works with no Google account
# and makes no API calls for these resources, and `terraform apply` can only fail. This
# challenge is graded on the plan; nothing is ever created.
terraform {
  required_version = ">= 1.9"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "8.12.0"
    }
  }
}

provider "google" {
  project      = var.project_id
  region       = var.region
  access_token = "lab-only-not-a-real-token"
}

variable "project_id" {
  description = "The apps project: GKE, the load balancer, the service accounts."
  type        = string
  default     = "example-zt-apps"
}

variable "project_number" {
  description = "The apps project's number."
  type        = string
  default     = "111111111111"
}

variable "data_project_number" {
  description = "The number of the project that holds the wiki's data bucket."
  type        = string
  default     = "222222222222"
}

variable "access_policy_id" {
  description = "The organization's Access Context Manager policy ID."
  type        = string
  default     = "123456789"
}

variable "ci_repository" {
  description = "The GitHub repository (owner/name) whose workflows deploy the wiki."
  type        = string
  default     = "example-org/wiki-deploy"
}

variable "region" {
  type    = string
  default = "us-central1"
}
