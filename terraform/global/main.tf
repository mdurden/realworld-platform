# Account-wide resources shared by every environment:
#   - GitHub Actions OIDC identity provider and the CI roles (iam.tf)
#   - ECR repositories: one image is built once and promoted dev -> prod,
#     so registries live outside the per-environment stacks
#   - S3 bucket for performance test baselines

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
}

# --- ECR ----------------------------------------------------------------------

resource "aws_ecr_repository" "this" {
  for_each = toset(var.ecr_repositories)

  name = each.value
  # Tags are git SHAs and are never overwritten, so a tag always identifies
  # exactly one build.
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
  }
}

resource "aws_ecr_lifecycle_policy" "this" {
  for_each   = aws_ecr_repository.this
  repository = each.value.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the most recent 100 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 100
      }
      action = { type = "expire" }
    }]
  })
}

# --- Performance results -------------------------------------------------------

resource "aws_s3_bucket" "perf" {
  bucket = "${var.project}-perf-results-${local.account_id}"
  tags = {
    backup-plan = var.perf_bucket_backup_plan
  }
}

resource "aws_s3_bucket_versioning" "perf" {
  bucket = aws_s3_bucket.perf.id
  versioning_configuration {
    status = "Enabled" # required by AWS Backup for S3
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "perf" {
  bucket = aws_s3_bucket.perf.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "perf" {
  bucket                  = aws_s3_bucket.perf.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "perf" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.perf.arn,
      "${aws_s3_bucket.perf.arn}/*",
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

resource "aws_s3_bucket_policy" "perf" {
  bucket = aws_s3_bucket.perf.id
  policy = data.aws_iam_policy_document.perf.json

  # S3 rejects concurrent changes to one bucket's policy and public access
  # block, so apply them one after the other.
  depends_on = [aws_s3_bucket_public_access_block.perf]
}

resource "aws_s3_bucket_lifecycle_configuration" "perf" {
  bucket = aws_s3_bucket.perf.id
  rule {
    id     = "expire-history"
    status = "Enabled"
    filter {
      prefix = "conduit-api/dev/history/"
    }
    expiration {
      days = 180
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
  rule {
    id     = "abort-incomplete-uploads"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}
