# Account- and owner-specific inputs. Everything that defines the shape of
# the environment is in main.tf, in version control and reviewed in PRs.

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "state_bucket" {
  description = "Terraform state bucket (output of terraform/bootstrap). Used to read the global stack's outputs."
  type        = string
}

variable "github_owner" {
  type = string
}

variable "hosted_zone_name" {
  description = "Existing public Route 53 zone, e.g. example.com."
  type        = string
}

variable "human_admin_role_arns" {
  description = "IAM roles (e.g. an SSO admin role) that get cluster-admin in addition to the Terraform apply role."
  type        = map(string)
  default     = {}
}

variable "eks_public_access_cidrs" {
  type    = list(string)
  default = ["0.0.0.0/0"]
}

variable "alert_emails" {
  type    = list(string)
  default = []
}
