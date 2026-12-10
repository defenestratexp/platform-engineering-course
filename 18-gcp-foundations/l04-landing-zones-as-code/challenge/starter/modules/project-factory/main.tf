# Project factory, first version. It "works": every request gets a project.

locals {
  r          = var.request
  project_id = "${local.r.team}-${local.r.app}-${local.r.env}"
  subnet     = try(local.r.network.subnet, null)
}

resource "terraform_data" "folder" {
  input = {
    type = "google_folder"
    args = {
      display_name = local.r.env
      parent       = "organizations/${var.org.org_id}"
    }
  }
}

resource "terraform_data" "project" {
  input = {
    type = "google_project"
    args = {
      project_id      = local.project_id
      name            = local.project_id
      folder_id       = "folders/${local.r.env}"
      billing_account = "01AB23-C4D5E6-F7A8B9"
      labels = {
        team = local.r.team
        env  = local.r.env
      }
    }
  }
}

resource "terraform_data" "service" {
  for_each = toset(local.r.apis)
  input = {
    type = "google_project_service"
    args = {
      project = local.project_id
      service = each.value
    }
  }
}

resource "terraform_data" "deployer" {
  input = {
    type = "google_service_account"
    args = {
      project    = local.project_id
      account_id = "deployer"
    }
  }
}

resource "terraform_data" "owners" {
  input = {
    type = "google_project_iam_binding"
    args = {
      project = local.project_id
      role    = "roles/editor"
      members = ["group:${local.r.owners_group}"]
    }
  }
}

resource "terraform_data" "deployer_owner" {
  input = {
    type = "google_project_iam_member"
    args = {
      project = local.project_id
      role    = "roles/owner"
      member  = "serviceAccount:deployer@${local.project_id}.iam.gserviceaccount.com"
    }
  }
}

resource "terraform_data" "ci_token_creator" {
  input = {
    type = "google_project_iam_member"
    args = {
      project = local.project_id
      role    = "roles/iam.serviceAccountTokenCreator"
      member  = "serviceAccount:${var.org.ci_service_account}"
    }
  }
}

resource "terraform_data" "network_user" {
  count = local.subnet == null ? 0 : 1
  input = {
    type = "google_project_iam_member"
    args = {
      project = var.network.host_project
      role    = "roles/compute.networkUser"
      member  = "serviceAccount:deployer@${local.project_id}.iam.gserviceaccount.com"
    }
  }
}
