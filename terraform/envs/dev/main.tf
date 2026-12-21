data "terraform_remote_state" "global" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "global/terraform.tfstate"
    region = var.region
  }
}

module "environment" {
  source = "../../stacks/environment"

  environment = "dev"

  # Network: one NAT gateway and only the free S3 gateway endpoint. An AZ
  # outage can cut egress, which is acceptable for dev.
  vpc_cidr            = "10.10.0.0/16"
  az_count            = 3
  single_nat_gateway  = true
  interface_endpoints = []

  # EKS
  kubernetes_version      = "1.36"
  eks_public_access_cidrs = var.eks_public_access_cidrs
  cluster_admin_principal_arns = merge(
    { tf-apply = data.terraform_remote_state.global.outputs.tf_apply_role_arn },
    var.human_admin_role_arns,
  )
  cluster_viewer_principal_arns = {
    tf-plan = data.terraform_remote_state.global.outputs.tf_plan_role_arn
  }
  # The account this runs in has an organization policy (SCP) that allows
  # instance types up to medium only; t3.large is denied. The cluster
  # autoscaler adds nodes when pods do not fit.
  node_instance_types = ["t3.medium", "t3a.medium"]
  node_capacity_type  = "SPOT"
  node_min_per_az     = 1
  node_max_per_az     = 3

  # Data: single-AZ, small, deletable.
  db_instance_class        = "db.t4g.micro"
  db_multi_az              = false
  db_backup_retention_days = 7 # the only DB backup here while AWS Backup is off
  cache_node_type          = "cache.t4g.micro"
  cache_num_nodes          = 1
  deletion_protection      = false

  # The same SCP denies AWS Backup in this account. RDS automated backups
  # (daily, point-in-time restore) still run; see docs/known-gaps.md.
  enable_aws_backup     = false
  backup_retention_days = 7

  hosted_zone_name = var.hosted_zone_name
  app_hostname     = var.hosted_zone_name == "" ? "" : "conduit-dev.${var.hosted_zone_name}"
  gitops_repo_url  = "https://github.com/${var.github_owner}/realworld-platform.git"
  gitops_revision  = "main"
  argocd_ha        = false

  alert_emails       = var.alert_emails
  log_retention_days = 14
}

output "cluster_name" {
  value = module.environment.cluster_name
}

output "app_url" {
  value = module.environment.app_url
}

output "kubeconfig_command" {
  value = module.environment.kubeconfig_command
}

output "alerts_topic_arn" {
  value = module.environment.alerts_topic_arn
}
