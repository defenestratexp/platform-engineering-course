terraform {
  required_version = ">= 1.9.0"
}

module "scratch" {
  source = "../../modules/bucket"
  name   = "checkout-sandbox-${var.owner}"
  public = true
}
