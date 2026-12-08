# Larkspur production. Applied by the infra pipeline on merge to main.

module "vpc_main" {
  source = "../../modules/network"
  name   = "lark-vpc"
}

module "cluster_use1" {
  source  = "../../modules/gke-cluster"
  name    = "lark-prod-use1"
  region  = "us-east1"
  network = module.vpc_main.id
}

module "cluster_euw1" {
  source  = "../../modules/gke-cluster"
  name    = "lark-prod-euw1"
  region  = "europe-west1"
  network = module.vpc_main.id
}

module "orders_db" {
  source  = "../../modules/cloudsql-postgres"
  name    = "orders-db"
  network = module.vpc_main.id
  tier    = "db-custom-8-30720"
}

module "ledger_db" {
  source  = "../../modules/cloudsql-postgres"
  name    = "ledger-db"
  network = module.vpc_main.id
}

# Reports moved to the data warehouse in Q1; kept "just in case".
module "legacy_reports_db" {
  source  = "../../modules/cloudsql-postgres"
  name    = "reports-db"
  network = module.vpc_main.id
}

module "session_cache" {
  source  = "../../modules/memorystore-redis"
  name    = "session-cache"
  network = module.vpc_main.id
}

module "events_topic" {
  source = "../../modules/pubsub-topic"
  name   = "order-events"
}

module "invoices_bucket" {
  source = "../../modules/gcs-bucket"
  name   = "lark-invoices"
}

module "audit_bucket" {
  source = "../../modules/gcs-bucket"
  name   = "lark-audit-archive"
}
