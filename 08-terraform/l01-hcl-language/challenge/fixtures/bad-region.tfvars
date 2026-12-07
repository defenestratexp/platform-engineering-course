# Must be rejected at plan time: prod lists a region that isn't defined.
platform = {
  name      = "shop"
  base_cidr = "10.0.0.0/8"
  regions   = { "us-central1" = { index = 1 } }
  environments = {
    prod = {
      slot     = 0
      regions  = ["us-central1", "europe-west4"]
      services = { api = { port = 8080 } }
    }
  }
}
