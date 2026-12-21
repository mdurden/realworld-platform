variable "project" {
  type    = string
  default = "conduit"
}

variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging or prod."
  }
}

# --- Network ---

variable "vpc_cidr" {
  type = string
}

variable "az_count" {
  type    = number
  default = 3
}

variable "single_nat_gateway" {
  type = bool
}

variable "interface_endpoints" {
  type    = list(string)
  default = []
}

# --- EKS ---

variable "kubernetes_version" {
  type = string
}

variable "eks_public_access_cidrs" {
  type = list(string)
}

variable "cluster_admin_principal_arns" {
  type = map(string)
}

variable "cluster_viewer_principal_arns" {
  type    = map(string)
  default = {}
}

variable "node_instance_types" {
  type = list(string)
}

variable "node_capacity_type" {
  type    = string
  default = "ON_DEMAND"
}

variable "node_min_per_az" {
  type = number
}

variable "node_max_per_az" {
  type = number
}

# --- Data ---

variable "db_instance_class" {
  type = string
}

variable "db_multi_az" {
  type = bool
}

variable "db_backup_retention_days" {
  type = number
}

variable "cache_node_type" {
  type = string
}

variable "cache_num_nodes" {
  type = number
}

variable "deletion_protection" {
  type = bool
}

# --- Backups ---

variable "enable_aws_backup" {
  description = <<-EOT
    Create the AWS Backup vault and daily plan. Turn off only where an
    organization policy (SCP) denies AWS Backup; RDS automated backups still
    run daily with point-in-time restore.
  EOT
  type        = bool
  default     = true
}

variable "backup_retention_days" {
  type = number
}

variable "backup_copy_vault_arn" {
  type    = string
  default = null
}

# --- DNS / GitOps / ops ---

variable "hosted_zone_name" {
  description = "Existing public Route 53 hosted zone, e.g. example.com. Empty disables DNS and TLS: the app is served over HTTP on the ALB's own DNS name."
  type        = string
  default     = ""
}

variable "app_hostname" {
  description = "Public hostname of the app, inside hosted_zone_name. Empty when hosted_zone_name is empty."
  type        = string
  default     = ""

  validation {
    condition     = (var.app_hostname == "") == (var.hosted_zone_name == "")
    error_message = "Set app_hostname and hosted_zone_name together, or leave both empty."
  }
}

variable "gitops_repo_url" {
  type = string
}

variable "gitops_revision" {
  type    = string
  default = "main"
}

variable "argocd_ha" {
  type    = bool
  default = false
}

variable "alert_emails" {
  type    = list(string)
  default = []
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}
