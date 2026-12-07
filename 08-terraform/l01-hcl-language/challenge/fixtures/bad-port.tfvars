# Must be rejected at plan time: port 80 is below 1024.
platform = {
  name      = "shop"
  base_cidr = "10.0.0.0/8"
  regions   = { "us-central1" = { index = 1 } }
  environments = {
    prod = {
      slot     = 0
      regions  = ["us-central1"]
      services = { web = { port = 80 } }
    }
  }
}
