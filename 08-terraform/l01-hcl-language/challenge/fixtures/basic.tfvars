platform = {
  name      = "shop"
  base_cidr = "10.0.0.0/8"

  regions = {
    "europe-west1" = { index = 0 }
    "us-central1"  = { index = 1 }
  }

  environments = {
    prod = {
      slot    = 0
      regions = ["europe-west1", "us-central1"]
      services = {
        api = { port = 8080, replicas = 3 }
        web = { port = 8443, replicas = 2, public = true }
      }
    }
    dev = {
      slot    = 1
      regions = ["us-central1"]
      services = {
        api = { port = 8080 }
      }
    }
  }
}
