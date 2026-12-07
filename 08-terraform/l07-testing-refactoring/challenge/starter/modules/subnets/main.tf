# Lays out subnets for a multi-region VPC. The network range is cut into four
# equal region blocks (one per region, in the order given). Inside each block the
# private subnet takes the first half and the public subnet the third quarter;
# the last quarter is kept free for growth.
#
# terraform_data stands in for google_compute_subnetwork, so the module runs
# without a cloud account.

locals {
  region_blocks = { for i, r in var.regions : r => cidrsubnet(var.cidr, 2, i) }

  subnets = merge([
    for r, block in local.region_blocks : {
      "${r}-private" = { region = r, tier = "private", cidr = cidrsubnet(block, 1, 0) }
      "${r}-public"  = { region = r, tier = "public", cidr = cidrsubnet(block, 2, 2) }
    }
  ]...)
}

resource "random_id" "suffix" {
  byte_length = 2
}

resource "terraform_data" "subnet" {
  for_each = local.subnets

  input = {
    name                  = "${var.name}-${each.value.region}-${each.value.tier}"
    region                = each.value.region
    cidr                  = each.value.cidr
    private_google_access = each.value.tier == "private"
  }
}
