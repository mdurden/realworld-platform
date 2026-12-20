# AWS-side observability resources. In-cluster tooling (Prometheus, Grafana,
# Alertmanager, Fluent Bit) is installed by Argo CD; this module provides what
# those tools write to, plus alarms for the managed services that Prometheus
# does not scrape directly.
#
#   SNS topic        single alert fan-out: Alertmanager, CloudWatch alarms
#                    and AWS Backup all publish here
#   log groups       container logs from Fluent Bit (EKS control plane, VPC
#                    flow logs, RDS and cache logs have their own groups)
#   S3 bucket        ALB access logs (query with Athena)
#   alarms           RDS and ElastiCache health

data "aws_caller_identity" "current" {}
data "aws_elb_service_account" "current" {}

# --- Alerts topic ----------------------------------------------------------------

resource "aws_sns_topic" "alerts" {
  name = "${var.name}-alerts"
  tags = var.tags
}

data "aws_iam_policy_document" "alerts" {
  statement {
    sid       = "AccountPublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }
  statement {
    sid       = "ServicePublish"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com", "cloudwatch.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts.json
}

resource "aws_sns_topic_subscription" "email" {
  for_each  = toset(var.alert_emails)
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = each.value
}

# --- Container logs ----------------------------------------------------------------

resource "aws_cloudwatch_log_group" "containers" {
  name              = "/eks/${var.cluster_name}/containers"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# --- ALB access logs ----------------------------------------------------------------

resource "aws_s3_bucket" "alb_logs" {
  bucket        = "${var.name}-alb-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = var.force_destroy
  tags          = var.tags
}

resource "aws_s3_bucket_public_access_block" "alb_logs" {
  bucket                  = aws_s3_bucket.alb_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Versioning keeps an overwritten or deleted log object for 7 days, so logs
# cannot be silently replaced.
resource "aws_s3_bucket_versioning" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

# ALB log delivery supports SSE-S3 only (not SSE-KMS).
resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    id     = "expire"
    status = "Enabled"
    filter {}
    expiration {
      days = var.log_retention_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 7
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "alb_logs" {
  statement {
    sid       = "ElbLogDelivery"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.alb_logs.arn}/alb/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]
    principals {
      type        = "AWS"
      identifiers = [data.aws_elb_service_account.current.arn]
    }
  }
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.alb_logs.arn,
      "${aws_s3_bucket.alb_logs.arn}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  policy = data.aws_iam_policy_document.alb_logs.json
}

# --- Managed service alarms ----------------------------------------------------

locals {
  db_alarms = {
    cpu-high = {
      metric    = "CPUUtilization"
      stat      = "Average"
      op        = "GreaterThanThreshold"
      threshold = 80
      periods   = 3
      desc      = "RDS CPU above 80% for 15 minutes"
    }
    storage-low = {
      metric    = "FreeStorageSpace"
      stat      = "Minimum"
      op        = "LessThanThreshold"
      threshold = 5 * 1024 * 1024 * 1024
      periods   = 1
      desc      = "RDS free storage below 5 GiB (autoscaling may be at its ceiling)"
    }
    memory-low = {
      metric    = "FreeableMemory"
      stat      = "Minimum"
      op        = "LessThanThreshold"
      threshold = 256 * 1024 * 1024
      periods   = 3
      desc      = "RDS freeable memory below 256 MiB"
    }
    connections-high = {
      metric    = "DatabaseConnections"
      stat      = "Maximum"
      op        = "GreaterThanThreshold"
      threshold = var.db_max_connections_alarm
      periods   = 3
      desc      = "RDS connections near the instance limit (check Prisma pool size x replicas)"
    }
  }

  cache_alarms = {
    cpu-high = {
      metric    = "EngineCPUUtilization"
      stat      = "Average"
      op        = "GreaterThanThreshold"
      threshold = 75
      periods   = 3
      desc      = "Cache engine CPU above 75%"
    }
    memory-high = {
      metric    = "DatabaseMemoryUsagePercentage"
      stat      = "Maximum"
      op        = "GreaterThanThreshold"
      threshold = 85
      periods   = 3
      desc      = "Cache memory above 85% (evictions likely)"
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "db" {
  for_each = local.db_alarms

  alarm_name          = "${var.name}-rds-${each.key}"
  alarm_description   = each.value.desc
  namespace           = "AWS/RDS"
  metric_name         = each.value.metric
  statistic           = each.value.stat
  comparison_operator = each.value.op
  threshold           = each.value.threshold
  period              = 300
  evaluation_periods  = each.value.periods
  treat_missing_data  = "breaching"
  dimensions = {
    DBInstanceIdentifier = var.db_identifier
  }
  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
  tags          = var.tags
}

resource "aws_cloudwatch_metric_alarm" "cache" {
  for_each = local.cache_alarms

  alarm_name          = "${var.name}-cache-${each.key}"
  alarm_description   = each.value.desc
  namespace           = "AWS/ElastiCache"
  metric_name         = each.value.metric
  statistic           = each.value.stat
  comparison_operator = each.value.op
  threshold           = each.value.threshold
  period              = 300
  evaluation_periods  = each.value.periods
  treat_missing_data  = "notBreaching"
  dimensions = {
    ReplicationGroupId = var.cache_replication_group_id
  }
  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]
  tags          = var.tags
}
