# cloudsql-postgres module (body trimmed for the snapshot).
variable "name" {
  type        = string
  description = "Name of the resource this module creates."
}
variable "network" { type = string }
variable "tier" {
  type    = string
  default = "db-custom-2-7680"
}
