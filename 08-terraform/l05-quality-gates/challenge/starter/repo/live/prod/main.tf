terraform {
  required_version = ">= 1.9.0"
}

locals {
  labels = {
    team        = "checkout"
    cost-center = "cc-4410"
    env         = "prod"
  }
}

module "logs" {
  source  = "../../modules/bucket"
  name    = "checkout-prod-logs"
  labels  = local.labels
  readers = ["group:checkout-oncall@example.com"]
}

# Static assets behind the CDN. The CDN reads them with its own identity, so
# nothing here needs allUsers.
module "website" {
  source = "../../modules/bucket"
  name   = "checkout-prod-site"
  labels = local.labels
  public = true
}

# Stands in for a Pub/Sub topic. Topics are not buckets; the public-bucket rule
# does not apply to them.
resource "terraform_data" "events" {
  input = {
    kind        = "pubsub_topic"
    name        = "checkout-prod-events"
    labels      = local.labels
    iam_members = ["allUsers"]
  }
}

# Stands in for a Cloud DNS managed zone.
resource "terraform_data" "dns_zone" {
  input = {
    kind   = "dns_zone"
    name   = "checkout-prod"
    labels = { team = "", env = "prod" }
  }
}
