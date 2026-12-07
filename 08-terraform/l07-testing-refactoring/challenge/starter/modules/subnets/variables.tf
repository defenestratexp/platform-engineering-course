variable "name" {
  type        = string
  description = "Network name prefix: lowercase letters, digits and dashes, starting with a letter, 2-21 characters."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name))
    error_message = "name must be 2-21 characters of lowercase letters, digits and dashes, starting with a letter."
  }
}

variable "cidr" {
  type        = string
  description = "IPv4 range for the whole network, from /12 to /20."

  validation {
    condition     = can(cidrnetmask(var.cidr)) && can(regex("/(1[2-9]|20)$", var.cidr))
    error_message = "cidr must be an IPv4 range with a prefix length from /12 to /20."
  }
}

variable "regions" {
  type        = list(string)
  description = "Regions to lay out, 1 to 4 of them, no duplicates. Order matters: it decides each region's block."

  validation {
    condition     = length(var.regions) >= 1 && length(var.regions) <= 4 && length(distinct(var.regions)) == length(var.regions)
    error_message = "regions must hold 1 to 4 distinct region names."
  }
}
