output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_endpoint" {
  value = module.eks.cluster_endpoint
}

output "cluster_certificate_authority_data" {
  value = module.eks.cluster_certificate_authority_data
}

output "cluster_version" {
  value = module.eks.cluster_version
}

output "node_security_group_id" {
  description = "Security group of the worker nodes; pods use it too (no per-pod security groups)."
  value       = module.eks.node_security_group_id
}

output "cluster_primary_security_group_id" {
  value = module.eks.cluster_primary_security_group_id
}

output "control_plane_log_group_name" {
  value = module.eks.cloudwatch_log_group_name
}
