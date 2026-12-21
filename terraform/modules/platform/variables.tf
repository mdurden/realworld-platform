variable "environment" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "account_id" {
  type = string
}

variable "region" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

# All four are empty (null for the ARNs) when the environment has no domain.
variable "hosted_zone_name" {
  type = string
}

variable "hosted_zone_arn" {
  type    = string
  default = null
}

variable "app_hostname" {
  type = string
}

variable "acm_certificate_arn" {
  type    = string
  default = null
}

variable "app_secret_name" {
  type = string
}

variable "db_master_secret_arn" {
  type = string
}

variable "grafana_admin_secret" {
  description = "Secrets Manager secret name holding the Grafana admin login (keys username, password)."
  type        = string
}

variable "readable_secret_arns" {
  description = "Secrets Manager ARNs External Secrets may read."
  type        = list(string)
}

variable "secrets_kms_key_arns" {
  description = "KMS keys that encrypt those secrets; External Secrets gets kms:Decrypt on these only."
  type        = list(string)
}

variable "alerts_topic_arn" {
  type = string
}

variable "container_log_group_name" {
  type = string
}

variable "container_log_group_arn" {
  type = string
}

variable "alb_logs_bucket" {
  type = string
}

variable "backup_plan_name" {
  description = "Value for the backup-plan tag applied to EBS volumes by the gp3 StorageClass."
  type        = string
}

variable "gitops_repo_url" {
  description = "HTTPS URL of the platform repository Argo CD syncs from."
  type        = string
}

variable "gitops_revision" {
  description = "Branch, tag or commit Argo CD tracks."
  type        = string
  default     = "main"
}

variable "argocd_chart_version" {
  type    = string
  default = "10.20.12"
}

variable "argocd_apps_chart_version" {
  type    = string
  default = "2.0.10"
}

variable "ha" {
  description = "Run multiple replicas of stateless Argo CD components."
  type        = bool
  default     = false
}

variable "tags" {
  type    = map(string)
  default = {}
}
