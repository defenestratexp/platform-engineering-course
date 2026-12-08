# Provided by the course. Don't change it: verify.sh checks it, and sets every variable.
variable "project_id" {
  description = "The project to deploy into."
  type        = string
}

variable "project_number" {
  description = "The project's number (gcloud projects describe PROJECT_ID --format='value(projectNumber)'). Needed for Google-managed service agent addresses."
  type        = string
}

variable "region" {
  description = "Region for the Cloud Run service."
  type        = string
  default     = "us-central1"
}

variable "image" {
  description = "Container image of the push handler from l25, in Artifact Registry."
  type        = string
}

variable "downstream_url" {
  description = "Base URL of the records API the handler calls."
  type        = string
  default     = "https://records.example.com"
}
