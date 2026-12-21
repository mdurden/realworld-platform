# One complete environment. envs/dev and envs/prod each call this stack with
# their own sizing, so the two environments cannot drift structurally: a
# difference between them is always a visible input value.

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name        = "${var.project}-${var.environment}"
  backup_plan = "${var.project}-${var.environment}"
  tags = merge(var.tags, {
    project     = var.project
    environment = var.environment
    managed-by  = "terraform"
  })
  backup_tags = { "backup-plan" = local.backup_plan }
}

module "network" {
  source = "../../modules/network"

  name                = local.name
  cidr                = var.vpc_cidr
  az_count            = var.az_count
  single_nat_gateway  = var.single_nat_gateway
  interface_endpoints = var.interface_endpoints
  log_retention_days  = var.log_retention_days
  tags                = local.tags
}

module "eks" {
  source = "../../modules/eks"

  name                  = local.name
  kubernetes_version    = var.kubernetes_version
  vpc_id                = module.network.vpc_id
  private_subnet_ids    = module.network.private_subnet_ids
  public_access_cidrs   = var.eks_public_access_cidrs
  admin_principal_arns  = var.cluster_admin_principal_arns
  viewer_principal_arns = var.cluster_viewer_principal_arns
  node_instance_types   = var.node_instance_types
  node_capacity_type    = var.node_capacity_type
  node_min_per_az       = var.node_min_per_az
  node_max_per_az       = var.node_max_per_az
  log_retention_days    = var.log_retention_days
  tags                  = local.tags
}

module "data" {
  source = "../../modules/data"

  name                     = local.name
  vpc_id                   = module.network.vpc_id
  db_subnet_group_name     = module.network.database_subnet_group_name
  database_subnet_ids      = module.network.database_subnet_ids
  allowed_security_groups  = { eks_nodes = module.eks.node_security_group_id }
  db_instance_class        = var.db_instance_class
  db_multi_az              = var.db_multi_az
  db_backup_retention_days = var.db_backup_retention_days
  deletion_protection      = var.deletion_protection
  cache_node_type          = var.cache_node_type
  cache_num_nodes          = var.cache_num_nodes
  secret_prefix            = "${var.project}/${var.environment}"
  backup_tags              = local.backup_tags
  log_retention_days       = var.log_retention_days
  tags                     = local.tags
}

module "observability" {
  source = "../../modules/observability"

  name                       = local.name
  cluster_name               = module.eks.cluster_name
  db_identifier              = module.data.db_identifier
  cache_replication_group_id = module.data.cache_replication_group_id
  alert_emails               = var.alert_emails
  log_retention_days         = var.log_retention_days
  force_destroy              = !var.deletion_protection
  tags                       = local.tags
}

module "backup" {
  source = "../../modules/backup"
  count  = var.enable_aws_backup ? 1 : 0

  name                 = local.backup_plan
  retention_days       = var.backup_retention_days
  copy_to_vault_arn    = var.backup_copy_vault_arn
  enable_notifications = true
  sns_topic_arn        = module.observability.alerts_topic_arn
  force_destroy        = !var.deletion_protection
  tags                 = local.tags
}

# --- DNS and TLS -------------------------------------------------------------------
#
# Only with a domain. Without one (hosted_zone_name = ""), nothing here is
# created, external-dns is not deployed, and the Ingress serves plain HTTP on
# the ALB's own *.elb.amazonaws.com name.

locals {
  dns_enabled = var.hosted_zone_name != ""
}

data "aws_route53_zone" "this" {
  count        = local.dns_enabled ? 1 : 0
  name         = var.hosted_zone_name
  private_zone = false
}

resource "aws_acm_certificate" "app" {
  count             = local.dns_enabled ? 1 : 0
  domain_name       = var.app_hostname
  validation_method = "DNS"
  tags              = local.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "app_validation" {
  for_each = {
    for o in flatten(aws_acm_certificate.app[*].domain_validation_options) : o.domain_name => {
      name   = o.resource_record_name
      type   = o.resource_record_type
      record = o.resource_record_value
    }
  }

  zone_id         = data.aws_route53_zone.this[0].zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "app" {
  count                   = local.dns_enabled ? 1 : 0
  certificate_arn         = aws_acm_certificate.app[0].arn
  validation_record_fqdns = [for r in aws_route53_record.app_validation : r.fqdn]
}

# --- Kubernetes platform hand-off --------------------------------------------------

module "platform" {
  source = "../../modules/platform"

  environment              = var.environment
  cluster_name             = module.eks.cluster_name
  account_id               = data.aws_caller_identity.current.account_id
  region                   = data.aws_region.current.region
  vpc_id                   = module.network.vpc_id
  vpc_cidr                 = module.network.vpc_cidr
  hosted_zone_name         = var.hosted_zone_name
  hosted_zone_arn          = one(data.aws_route53_zone.this[*].arn)
  app_hostname             = var.app_hostname
  acm_certificate_arn      = one(aws_acm_certificate_validation.app[*].certificate_arn)
  app_secret_name          = module.data.app_secret_name
  db_master_secret_arn     = module.data.db_master_secret_arn
  readable_secret_arns     = [module.data.app_secret_arn, module.data.db_master_secret_arn, module.data.grafana_admin_secret_arn]
  grafana_admin_secret     = module.data.grafana_admin_secret_name
  secrets_kms_key_arns     = [module.data.kms_key_arn]
  alerts_topic_arn         = module.observability.alerts_topic_arn
  container_log_group_name = module.observability.container_log_group_name
  container_log_group_arn  = module.observability.container_log_group_arn
  alb_logs_bucket          = module.observability.alb_logs_bucket
  backup_plan_name         = local.backup_plan
  gitops_repo_url          = var.gitops_repo_url
  gitops_revision          = var.gitops_revision
  ha                       = var.argocd_ha
  tags                     = local.tags

  # Add-ons need nodes, and the EKS module's addons (CNI, CoreDNS) must be up
  # before Argo CD can schedule.
  depends_on = [module.eks]
}
