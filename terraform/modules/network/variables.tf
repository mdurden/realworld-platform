variable "name" {
  description = "Name prefix, normally the environment name (e.g. conduit-dev)."
  type        = string
}

variable "cidr" {
  description = "VPC CIDR. Must be /16 for the subnet layout in main.tf."
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = endswith(var.cidr, "/16")
    error_message = "The subnet layout assumes a /16 VPC CIDR."
  }
}

variable "az_count" {
  type    = number
  default = 3

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 4
    error_message = "Use 2 to 4 availability zones."
  }
}

variable "single_nat_gateway" {
  description = "One shared NAT gateway (cheaper, but an AZ outage cuts egress for all AZs) instead of one per AZ."
  type        = bool
  default     = false
}

variable "interface_endpoints" {
  description = "AWS services to expose through interface VPC endpoints, e.g. [\"ecr.api\", \"ecr.dkr\", \"sts\", \"logs\", \"secretsmanager\"]."
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}
