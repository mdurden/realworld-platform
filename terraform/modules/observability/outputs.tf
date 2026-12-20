output "alerts_topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "container_log_group_name" {
  value = aws_cloudwatch_log_group.containers.name
}

output "container_log_group_arn" {
  value = aws_cloudwatch_log_group.containers.arn
}

output "alb_logs_bucket" {
  value = aws_s3_bucket.alb_logs.bucket
}
