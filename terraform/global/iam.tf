# GitHub Actions authenticates to AWS with short-lived OIDC tokens. No AWS
# access keys are stored in GitHub. Each role trusts only specific
# repository + ref/environment combinations (the token's "sub" claim).
#
#   conduit-ci          app repos, main branch only: push images, perf results
#   conduit-tf-plan     platform repo pull requests: read-only plan
#   conduit-tf-apply    platform repo, GitHub environments dev/prod only
#                       (prod requires reviewer approval in GitHub)

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  oidc_sub = "token.actions.githubusercontent.com:sub"
  oidc_aud = "token.actions.githubusercontent.com:aud"
}

data "aws_iam_policy_document" "trust" {
  for_each = {
    ci = [for r in var.app_repos : "repo:${var.github_owner}/${r}:ref:refs/heads/main"]
    tf_plan = [
      "repo:${var.github_owner}/${var.platform_repo}:pull_request",
      "repo:${var.github_owner}/${var.platform_repo}:ref:refs/heads/main",
    ]
    tf_apply = [
      "repo:${var.github_owner}/${var.platform_repo}:environment:dev",
      "repo:${var.github_owner}/${var.platform_repo}:environment:prod",
    ]
  }

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = local.oidc_aud
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = local.oidc_sub
      values   = each.value
    }
  }
}

# --- App CI -------------------------------------------------------------------

resource "aws_iam_role" "ci" {
  name                 = "${var.project}-ci"
  assume_role_policy   = data.aws_iam_policy_document.trust["ci"].json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "ci" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [for r in aws_ecr_repository.this : r.arn]
  }
  statement {
    sid       = "PerfResults"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${aws_s3_bucket.perf.arn}/*"]
  }
  statement {
    sid       = "PerfResultsList"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.perf.arn]
  }
}

resource "aws_iam_role_policy" "ci" {
  name   = "ci"
  role   = aws_iam_role.ci.id
  policy = data.aws_iam_policy_document.ci.json
}

# --- Terraform plan (pull requests) ------------------------------------------

data "aws_kms_alias" "state" {
  name = "alias/${var.project}-tfstate"
}

resource "aws_iam_role" "tf_plan" {
  name               = "${var.project}-tf-plan"
  assume_role_policy = data.aws_iam_policy_document.trust["tf_plan"].json
}

resource "aws_iam_role_policy_attachment" "tf_plan_readonly" {
  role       = aws_iam_role.tf_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "tf_plan" {
  statement {
    sid     = "StateRead"
    actions = ["s3:GetObject", "s3:ListBucket"]
    resources = [
      "arn:aws:s3:::${var.project}-tfstate-${local.account_id}",
      "arn:aws:s3:::${var.project}-tfstate-${local.account_id}/*",
    ]
  }
  statement {
    sid       = "StateDecrypt"
    actions   = ["kms:Decrypt"]
    resources = [data.aws_kms_alias.state.target_key_arn]
  }
  # Refreshing aws_secretsmanager_secret_version reads the value. Scoped to
  # this project's secrets; fork PRs cannot obtain an OIDC token at all.
  statement {
    sid       = "AppSecretsRefresh"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:aws:secretsmanager:${var.region}:${local.account_id}:secret:${var.project}/*"]
  }
}

resource "aws_iam_role_policy" "tf_plan" {
  name   = "tf-plan"
  role   = aws_iam_role.tf_plan.id
  policy = data.aws_iam_policy_document.tf_plan.json
}

# --- Terraform apply (main branch, GitHub environments) ----------------------

resource "aws_iam_role" "tf_apply" {
  name               = "${var.project}-tf-apply"
  assume_role_policy = data.aws_iam_policy_document.trust["tf_apply"].json
}

# Known gap: AdministratorAccess is broader than needed. The next step is a
# policy generated from CloudTrail (IAM Access Analyzer) plus a permissions
# boundary so the role cannot create principals more powerful than itself.
resource "aws_iam_role_policy_attachment" "tf_apply_admin" {
  #checkov:skip=CKV_AWS_274:Known gap, see docs/known-gaps.md (least-privilege apply role).
  role       = aws_iam_role.tf_apply.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
