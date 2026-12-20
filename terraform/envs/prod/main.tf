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

  environment = "prod"

  # Network: one NAT gateway per AZ (an AZ failure does not take egress down
  # in the others) and interface endpoints so AWS API traffic stays private
  # and off the NAT gateways.
  vpc_cidr            = "10.20.0.0/16"
  az_count            = 3
  single_nat_gateway  = false
  interface_endpoints = ["ecr.api", "ecr.dkr", "sts", "logs", "secretsmanager", "elasticloadbalancing"]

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
  node_instance_types = ["m7i.large"]
  node_capacity_type  = "ON_DEMAND"
  node_min_per_az     = 1
  node_max_per_az     = 5

  # Data: Multi-AZ RDS with a standby, cache with a replica in another AZ.
  db_instance_class        = "db.m7g.large"
  db_multi_az              = true
  db_backup_retention_days = 14
  cache_node_type          = "cache.m7g.large"
  cache_num_nodes          = 2
  deletion_protection      = true

  backup_retention_days = 35
  # backup_copy_vault_arn = "arn:aws:backup:us-west-2:<account>:backup-vault:conduit-prod-dr"

  hosted_zone_name = var.hosted_zone_name
  app_hostname     = var.hosted_zone_name == "" ? "" : "conduit.${var.hosted_zone_name}"
  gitops_repo_url  = "https://github.com/${var.github_owner}/realworld-platform.git"
  gitops_revision  = "main"
  argocd_ha        = true

  alert_emails       = var.alert_emails
  log_retention_days = 90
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
