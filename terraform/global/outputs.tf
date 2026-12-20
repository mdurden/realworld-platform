output "ci_role_arn" {
  description = "Set as repository variable AWS_CI_ROLE_ARN in conduit-api and conduit-web."
  value       = aws_iam_role.ci.arn
}

output "tf_plan_role_arn" {
  description = "Set as repository variable AWS_TF_PLAN_ROLE_ARN in realworld-platform."
  value       = aws_iam_role.tf_plan.arn
}

output "tf_apply_role_arn" {
  description = "Set as repository variable AWS_TF_APPLY_ROLE_ARN in realworld-platform."
  value       = aws_iam_role.tf_apply.arn
}

output "ecr_registry" {
  value = "${local.account_id}.dkr.ecr.${var.region}.amazonaws.com"
}

output "ecr_repository_urls" {
  value = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}

output "perf_results_bucket" {
  description = "Set as repository variable PERF_RESULTS_BUCKET in conduit-api."
  value       = aws_s3_bucket.perf.bucket
}
