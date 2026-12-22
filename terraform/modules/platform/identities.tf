# EKS Pod Identity roles for in-cluster components that call AWS APIs.
#
# Each role is bound to exactly one namespace/service-account pair and carries
# only the permissions that component needs. The add-ons themselves are
# installed by Argo CD; the service-account names below must match the Helm
# values under gitops/addons/.

module "aws_lb_controller" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                            = "${var.cluster_name}-aws-lbc"
  attach_aws_lb_controller_policy = true

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }
  tags = var.tags
}

module "external_dns" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  # Only with a domain; external-dns is not deployed without one.
  create = var.hosted_zone_name != ""

  name                          = "${var.cluster_name}-external-dns"
  attach_external_dns_policy    = true
  external_dns_hosted_zone_arns = compact([var.hosted_zone_arn])

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "external-dns"
      service_account = "external-dns"
    }
  }
  tags = var.tags
}

module "external_secrets" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                                  = "${var.cluster_name}-external-secrets"
  attach_external_secrets_policy        = true
  external_secrets_secrets_manager_arns = var.readable_secret_arns
  external_secrets_kms_key_arns         = var.secrets_kms_key_arns
  external_secrets_kms_decrypt_all_keys = false
  external_secrets_create_permission    = false

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "external-secrets"
      service_account = "external-secrets"
    }
  }
  tags = var.tags
}

module "cluster_autoscaler" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                             = "${var.cluster_name}-cluster-autoscaler"
  attach_cluster_autoscaler_policy = true
  cluster_autoscaler_cluster_names = [var.cluster_name]

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "kube-system"
      service_account = "cluster-autoscaler"
    }
  }
  tags = var.tags
}

module "fluent_bit" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                 = "${var.cluster_name}-fluent-bit"
  attach_custom_policy = true
  policy_statements = [{
    sid       = "ShipContainerLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = [var.container_log_group_arn, "${var.container_log_group_arn}:*"]
  }]

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "logging"
      service_account = "fluent-bit"
    }
  }
  tags = var.tags
}

# Grafana reads CloudWatch metrics (RDS, ElastiCache, ALB) so one dashboard
# can show the app and its managed dependencies. Log queries are limited to
# the container log group: VPC flow logs and the EKS audit log stay out of
# reach of anyone who can open Grafana.
module "grafana" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                 = "${var.cluster_name}-grafana"
  attach_custom_policy = true
  policy_statements = [
    {
      # These actions do not support resource-level permissions.
      sid = "CloudWatchRead"
      actions = [
        "cloudwatch:DescribeAlarms",
        "cloudwatch:GetMetricData",
        "cloudwatch:GetMetricStatistics",
        "cloudwatch:ListMetrics",
        "ec2:DescribeInstances",
        "ec2:DescribeRegions",
        "ec2:DescribeTags",
        "logs:DescribeLogGroups",
        "logs:GetQueryResults",
        "logs:StopQuery",
        "tag:GetResources",
      ]
      resources = ["*"]
    },
    {
      sid = "ContainerLogsRead"
      actions = [
        "logs:GetLogEvents",
        "logs:GetLogGroupFields",
        "logs:StartQuery",
      ]
      resources = [var.container_log_group_arn, "${var.container_log_group_arn}:*"]
    }
  ]

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "monitoring"
      service_account = "grafana"
    }
  }
  tags = var.tags
}

# Alertmanager publishes to the shared alerts topic (SigV4 SNS receiver).
module "alertmanager" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                 = "${var.cluster_name}-alertmanager"
  attach_custom_policy = true
  policy_statements = [{
    sid       = "PublishAlerts"
    actions   = ["sns:Publish"]
    resources = [var.alerts_topic_arn]
  }]

  associations = {
    this = {
      cluster_name    = var.cluster_name
      namespace       = "monitoring"
      service_account = "alertmanager"
    }
  }
  tags = var.tags
}
