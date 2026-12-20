variable "name" {
  description = "Plan and vault name. Resources tagged backup-plan=<name> are backed up."
  type        = string
}

variable "schedule" {
  description = "Cron expression (UTC)."
  type        = string
  default     = "cron(0 5 * * ? *)"
}

variable "retention_days" {
  type    = number
  default = 35
}

variable "copy_to_vault_arn" {
  description = "Optional vault in another region (or account) to copy each recovery point to."
  type        = string
  default     = null
}

variable "enable_notifications" {
  description = "Send vault events to sns_topic_arn. A separate flag keeps count known at plan time."
  type        = bool
  default     = false
}

variable "sns_topic_arn" {
  type    = string
  default = null
}

variable "force_destroy" {
  description = "Allow destroying the vault with recovery points in it (throwaway environments only)."
  type        = bool
  default     = false
}

variable "tags" {
  type    = map(string)
  default = {}
}
