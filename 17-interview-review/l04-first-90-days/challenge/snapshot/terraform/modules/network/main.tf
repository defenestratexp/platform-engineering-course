# network module (body trimmed for the snapshot).
variable "name" {
  type        = string
  description = "Name of the resource this module creates."
}
output "id" { value = "projects/example/global/networks/${var.name}" }
