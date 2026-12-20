output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "cluster_certificate_authority_data" {
  value = module.eks.cluster_certificate_authority_data
}

output "app_url" {
  value = "https://${var.app_hostname}"
}

output "vpc_id" {
  value = module.network.vpc_id
}

output "db_address" {
  value = module.data.db_address
}

output "alerts_topic_arn" {
  value = module.observability.alerts_topic_arn
}

output "backup_vault" {
  value = module.backup.vault_name
}

output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${data.aws_region.current.region} --name ${module.eks.cluster_name}"
}
