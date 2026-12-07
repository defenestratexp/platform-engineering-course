# The service stacks, as they grew: one copy per team, edited by hand.
# Every stack has a name suffix, a service record and a config file for the deploy tool.

terraform {
  required_version = ">= 1.9.0"

  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }
}

# Shared by every stack.
resource "random_pet" "platform" {
  length = 2
}

# ------------------------------------------------------------------ payments ----

resource "random_id" "payments_suffix" {
  byte_length = 4
  keepers = {
    service = "payments"
  }
}

resource "terraform_data" "payments_service" {
  input = {
    name     = "payments-${random_id.payments_suffix.hex}"
    platform = random_pet.platform.id
    region   = "europe-west1"
    tier     = "critical"
    replicas = 3
    labels = {
      team       = "payments"
      tier       = "critical"
      managed-by = "terraform"
    }
  }
}

resource "local_file" "payments_config" {
  filename        = "${path.module}/out/payments.json"
  file_permission = "0644"
  content = jsonencode({
    service  = "payments-${random_id.payments_suffix.hex}"
    region   = "europe-west1"
    replicas = 3
  })
}

# -------------------------------------------------------------------- search ----

resource "random_id" "search_suffix" {
  byte_length = 4
  keepers = {
    service = "search"
  }
}

resource "terraform_data" "search_service" {
  input = {
    name     = "search-${random_id.search_suffix.hex}"
    platform = random_pet.platform.id
    region   = "us-central1"
    tier     = "standard"
    replicas = 2
    labels = {
      team       = "search"
      tier       = "standard"
      managed-by = "terraform"
    }
  }
}

resource "local_file" "search_config" {
  filename        = "${path.module}/out/search.json"
  file_permission = "0644"
  content = jsonencode({
    service  = "search-${random_id.search_suffix.hex}"
    region   = "us-central1"
    replicas = 2
  })
}

# -------------------------------------------------------------------- ledger ----
# Ledger was created later by copying payments. Audit asked for longer suffixes and a
# compliance label, so it was edited by hand.

resource "random_id" "ledger_suffix" {
  byte_length = 6
  keepers = {
    service = "ledger"
  }
}

resource "terraform_data" "ledger_service" {
  input = {
    name     = "ledger-${random_id.ledger_suffix.hex}"
    platform = random_pet.platform.id
    region   = "europe-west1"
    tier     = "critical"
    replicas = 2
    labels = {
      team       = "ledger"
      tier       = "critical"
      managed-by = "terraform"
      compliance = "pci"
    }
  }
}

resource "local_file" "ledger_config" {
  filename        = "${path.module}/out/ledger.json"
  file_permission = "0644"
  content = jsonencode({
    service  = "ledger-${random_id.ledger_suffix.hex}"
    region   = "europe-west1"
    replicas = 2
  })
}

# ------------------------------------------------------------------- outputs ----

output "service_names" {
  description = "Service name per team, used by the deploy tool."
  value = {
    payments = terraform_data.payments_service.output.name
    search   = terraform_data.search_service.output.name
    ledger   = terraform_data.ledger_service.output.name
  }
}
