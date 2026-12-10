# Stage 4-projects: one project per request file, built by the project-factory module.
# Reads the earlier stages' outputs; owns nothing outside the projects it creates.

variable "requests_dir" {
  description = "Directory of project request YAML files, relative to this root module or absolute."
  type        = string
  default     = "../requests"
}

variable "stage_outputs_dir" {
  description = "Directory holding org.json and network.json from the earlier stages."
  type        = string
  default     = "../stage-outputs"
}

locals {
  req_dir = startswith(var.requests_dir, "/") ? var.requests_dir : "${path.root}/${var.requests_dir}"
  out_dir = startswith(var.stage_outputs_dir, "/") ? var.stage_outputs_dir : "${path.root}/${var.stage_outputs_dir}"

  org     = jsondecode(file("${local.out_dir}/org.json"))
  network = jsondecode(file("${local.out_dir}/network.json"))

  requests = {
    for f in fileset(local.req_dir, "*.yaml") :
    trimsuffix(f, ".yaml") => yamldecode(file("${local.req_dir}/${f}"))
  }
}

module "project" {
  source   = "./modules/project-factory"
  for_each = local.requests

  request = each.value
  org     = local.org
  network = local.network
}

output "projects" {
  value = {
    for k, m in module.project : k => {
      project_id     = m.project_id
      deployer_email = m.deployer_email
    }
  }
}
