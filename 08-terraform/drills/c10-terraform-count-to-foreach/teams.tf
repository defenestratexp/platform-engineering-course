# Merged last week: the team registry. It is the source of truth from now on,
# but nothing reads it yet. That is your job (see README.md).
variable "teams" {
  description = "Teams and the environments each one runs, keyed by team name."
  type = map(object({
    owner = string
    envs = map(object({
      cpu = string
    }))
  }))
  default = {
    payments = { owner = "pay-oncall", envs = { dev = { cpu = "2" }, prod = { cpu = "8" } } }
    search   = { owner = "search-sre", envs = { dev = { cpu = "2" }, prod = { cpu = "16" } } }
    ledger   = { owner = "ledger-team", envs = { prod = { cpu = "4" }, staging = { cpu = "2" } } }
  }
}
