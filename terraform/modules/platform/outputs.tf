output "pod_identity_role_arns" {
  value = {
    aws_load_balancer_controller = module.aws_lb_controller.iam_role_arn
    external_dns                 = module.external_dns.iam_role_arn
    external_secrets             = module.external_secrets.iam_role_arn
    cluster_autoscaler           = module.cluster_autoscaler.iam_role_arn
    fluent_bit                   = module.fluent_bit.iam_role_arn
    grafana                      = module.grafana.iam_role_arn
    alertmanager                 = module.alertmanager.iam_role_arn
  }
}

output "argocd_namespace" {
  value = helm_release.argocd.namespace
}
