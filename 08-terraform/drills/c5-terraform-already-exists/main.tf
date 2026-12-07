terraform {
  required_version = ">= 1.5"
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 3.6"
    }
  }
}

# Talks to the local Docker daemon. No cloud account involved.
provider "docker" {}

# The payments network. It was created by hand during the March incident and
# has carried live traffic ever since; this ticket is to bring it under
# Terraform along with the new data volume.
resource "docker_network" "payments" {
  name   = "drill-c5-payments"
  driver = "bridge"

  ipam_config {
    subnet = "172.31.250.0/24"
  }
}

resource "docker_volume" "payments_data" {
  name = "drill-c5-payments-data"
  labels {
    label = "team"
    value = "payments"
  }
}
