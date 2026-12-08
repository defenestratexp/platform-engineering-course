# gke-cluster module (body trimmed for the snapshot).
variable "name" {
  type        = string
  description = "Name of the resource this module creates."
}
variable "network" { type = string }
variable "region" { type = string }
