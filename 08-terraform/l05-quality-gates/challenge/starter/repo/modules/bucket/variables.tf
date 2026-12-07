variable "name" {
    type        = string
  description = "Bucket name."
}

variable "location" {
  type = string
  description = "Bucket location, for example US or EUROPE-WEST1."
  default     = "US"
}

variable "labels" {
  type        = map(string)
  description = "Labels for the bucket. Policy requires team and cost-center."
  default     = {}
}

variable "readers" {
  type        = list(string)
  description = "IAM members granted object read access."
  default     = []
}

variable "public" {
    type        = bool
  description = "Grant read access to allUsers. Only for public website assets."
  default     = false
}
