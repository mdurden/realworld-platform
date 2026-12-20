variable "name" {
  type = string
}

variable "kubernetes_version" {
  type    = string
  default = "1.36"
}

variable "vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  description = "One node group is created per subnet (i.e. per AZ)."
  type        = list(string)
}

variable "public_access_cidrs" {
  description = "CIDRs allowed to reach the public API endpoint. IAM authentication still applies."
  type        = list(string)
}

variable "admin_principal_arns" {
  description = "IAM principals granted cluster-admin, keyed by a short name."
  type        = map(string)
  default     = {}
}

variable "viewer_principal_arns" {
  description = "IAM principals granted read-only (including Secrets) access, keyed by a short name. Used by the Terraform plan role."
  type        = map(string)
  default     = {}
}

variable "node_instance_types" {
  type    = list(string)
  default = ["m7i.large"]
}

variable "node_capacity_type" {
  description = "ON_DEMAND or SPOT."
  type        = string
  default     = "ON_DEMAND"
}

variable "node_min_per_az" {
  type    = number
  default = 1
}

variable "node_max_per_az" {
  type    = number
  default = 4
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}
