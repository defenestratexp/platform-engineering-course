# Each stack keeps its own state. In production this would be a "gcs" (or "s3") backend
# with its own prefix; here it's a local file so the challenge needs no cloud.
terraform {
  backend "local" {
    path = "terraform.tfstate"
  }
}
