variable "region" {
  type    = string
  default = "us-east-1"
}

variable "project" {
  type    = string
  default = "conduit"
}

variable "github_owner" {
  description = "GitHub user or organization that owns the three repositories."
  type        = string
}

variable "platform_repo" {
  description = "Repository holding Terraform, GitOps manifests and the Helm chart."
  type        = string
  default     = "realworld-platform"
}

variable "app_repos" {
  description = "Application repositories allowed to push images and perf results."
  type        = list(string)
  default     = ["conduit-api", "conduit-web"]
}

variable "ecr_repositories" {
  type    = list(string)
  default = ["conduit-api", "conduit-web"]
}

variable "perf_bucket_backup_plan" {
  description = "Value of the backup-plan tag that puts the perf-results bucket into an AWS Backup plan."
  type        = string
  default     = "conduit-prod"
}
