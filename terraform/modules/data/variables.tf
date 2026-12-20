variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "db_subnet_group_name" {
  type = string
}

variable "database_subnet_ids" {
  type = list(string)
}

variable "allowed_security_groups" {
  description = <<-EOT
    Security groups allowed to connect to the database and cache, keyed by a
    static name (e.g. { eks_nodes = <sg id> }). A map, not a list, because the
    IDs are usually unknown until apply and for_each keys must be known at plan.
  EOT
  type        = map(string)
}

variable "postgres_version" {
  description = "Major version; RDS picks the latest minor and applies minor upgrades automatically."
  type        = string
  default     = "16"
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.medium"
}

variable "db_max_storage_gb" {
  description = "Storage autoscaling ceiling."
  type        = number
  default     = 100
}

variable "db_multi_az" {
  type    = bool
  default = true
}

variable "db_backup_retention_days" {
  description = "Automated backup / PITR window."
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Protect RDS from deletion and take a final snapshot. Disable only in throwaway environments."
  type        = bool
  default     = true
}

variable "cache_node_type" {
  type    = string
  default = "cache.t4g.small"
}

variable "cache_num_nodes" {
  type    = number
  default = 2
}

variable "secret_prefix" {
  description = "Secrets Manager name prefix, e.g. conduit/dev."
  type        = string
}

variable "backup_tags" {
  description = "Tags that select resources into the AWS Backup plan."
  type        = map(string)
  default     = {}
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}
