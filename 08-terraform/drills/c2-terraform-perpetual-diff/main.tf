terraform {
  required_version = ">= 1.5"
  required_providers {
    local = {
      source  = "hashicorp/local"
      version = "~> 2.9"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.14"
    }
  }
}

# Build manifest shipped next to the artifact. Release tooling reads
# generated_at to know when this build's config was produced.
resource "local_file" "build_manifest" {
  filename        = "${path.module}/out/build-manifest.txt"
  file_permission = "0644"
  content         = <<-EOT
    artifact     = payments-api
    version      = 4.12.0
    generated_at = ${timestamp()}
  EOT
}

# Login banner for the payments hosts. The on-call runbook greps it for the
# environment line before running anything destructive.
resource "local_file" "motd" {
  filename        = "${path.module}/out/motd"
  file_permission = "0644"
  content         = <<-EOT
    Payments API host. Changes go through Terraform.
  EOT

  provisioner "local-exec" {
    command = "echo 'environment: production' >> ${self.filename}"
  }
}
