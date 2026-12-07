variable "region" {
  description = "AWS region for the lab. The account comes from your credentials; it is never written here."
  type        = string
  default     = "us-east-1"
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version. null uses the current EKS default."
  type        = string
  default     = null
}

variable "instance_type" {
  description = "Node instance type (one Spot node)."
  type        = string
  default     = "t3.small"
}
