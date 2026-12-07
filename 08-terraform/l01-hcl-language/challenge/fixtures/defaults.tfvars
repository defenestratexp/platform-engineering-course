# Leaves out every optional attribute: replicas, public, and a whole services map.
platform = {
  name      = "lab"
  base_cidr = "172.16.0.0/12"

  regions = {
    "asia-east1" = { index = 7 }
  }

  environments = {
    sandbox = {
      slot    = 3
      regions = ["asia-east1"]
      services = {
        worker = { port = 9000 }
      }
    }
    empty = {
      slot    = 4
      regions = ["asia-east1"]
    }
  }
}
