variable "project_id" {
  description = "Google Cloud project to build the lab in. Never hard-code it; pass -var or TF_VAR_project_id."
  type        = string
}

variable "region" {
  description = "Region for the bucket."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Zone for the zonal cluster (a zonal cluster's control plane is covered by the GKE free tier on one cluster per billing account)."
  type        = string
  default     = "us-central1-a"
}

variable "machine_type" {
  description = "Node machine type. e2-small is the cheapest that runs; use e2-medium if system pods stay Pending."
  type        = string
  default     = "e2-small"
}
