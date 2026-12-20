variable "name" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "db_identifier" {
  type = string
}

variable "db_max_connections_alarm" {
  description = "Alarm threshold for RDS connections; set to ~80% of max_connections for the instance class."
  type        = number
  default     = 300
}

variable "cache_replication_group_id" {
  type = string
}

variable "alert_emails" {
  description = "Email addresses subscribed to the alerts topic (each must confirm the subscription)."
  type        = list(string)
  default     = []
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "force_destroy" {
  type    = bool
  default = false
}

variable "tags" {
  type    = map(string)
  default = {}
}
