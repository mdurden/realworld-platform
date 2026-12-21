# Argo CD bootstrap: the hand-off from Terraform to GitOps.
#
# Terraform installs exactly three things in the cluster:
#   1. Argo CD itself (Helm release)
#   2. A cluster Secret registering the in-cluster API server with Argo CD.
#      Its labels and annotations carry the AWS facts that only Terraform
#      knows (VPC ID, ACM certificate, secret ARNs, ...). ApplicationSets read
#      them with the cluster generator, so Git never contains account-specific
#      values. This is the "GitOps Bridge" pattern.
#   3. The root Application (app-of-apps) pointing at gitops/bootstrap.
# Everything else in the cluster is reconciled from Git. Argo CD itself is
# upgraded here by bumping argocd_chart_version (see docs/known-gaps.md for
# the self-managed alternative).

resource "helm_release" "argocd" {
  name             = "argo-cd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  namespace        = "argocd"
  create_namespace = true
  wait             = true
  timeout          = 900

  values = [yamlencode({
    global = {
      # Spread Argo CD components across zones.
      topologySpreadConstraints = [{
        maxSkew           = 1
        topologyKey       = "topology.kubernetes.io/zone"
        whenUnsatisfiable = "ScheduleAnyway"
      }]
    }
    configs = {
      params = {
        # The UI is reached through kubectl port-forward only; there is no
        # public ingress for Argo CD.
        "server.insecure" = true
      }
      cm = {
        "timeout.reconciliation" = "120s"
      }
    }
    controller     = { replicas = 1 }
    server         = { replicas = var.ha ? 2 : 1 }
    repoServer     = { replicas = var.ha ? 2 : 1 }
    applicationSet = { replicas = var.ha ? 2 : 1 }
  })]
}

resource "kubernetes_secret_v1" "in_cluster" {
  metadata {
    name      = "in-cluster"
    namespace = "argocd"
    labels = {
      "argocd.argoproj.io/secret-type" = "cluster"
      "environment"                    = var.environment
      # Selects the external-dns ApplicationSet; "false" without a domain.
      "enable_external_dns" = tostring(var.hosted_zone_name != "")
    }
    annotations = {
      aws_account_id       = var.account_id
      aws_region           = var.region
      aws_vpc_id           = var.vpc_id
      vpc_cidr             = var.vpc_cidr
      cluster_name         = var.cluster_name
      environment          = var.environment
      hosted_zone_name     = var.hosted_zone_name
      app_hostname         = var.app_hostname
      acm_certificate_arn  = var.acm_certificate_arn == null ? "" : var.acm_certificate_arn
      app_secret_name      = var.app_secret_name
      db_master_secret_arn = var.db_master_secret_arn
      grafana_admin_secret = var.grafana_admin_secret
      alerts_topic_arn     = var.alerts_topic_arn
      container_log_group  = var.container_log_group_name
      alb_logs_bucket      = var.alb_logs_bucket
      backup_plan          = var.backup_plan_name
      gitops_repo_url      = var.gitops_repo_url
      gitops_revision      = var.gitops_revision
    }
  }

  data = {
    name   = "in-cluster"
    server = "https://kubernetes.default.svc"
    config = jsonencode({ tlsClientConfig = { insecure = false } })
  }

  depends_on = [helm_release.argocd]
}

resource "helm_release" "argocd_root" {
  name       = "argocd-root"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version
  namespace  = "argocd"

  values = [yamlencode({
    applications = {
      root = {
        namespace  = "argocd"
        project    = "default"
        finalizers = ["resources-finalizer.argocd.argoproj.io"]
        source = {
          repoURL        = var.gitops_repo_url
          targetRevision = var.gitops_revision
          path           = "gitops/bootstrap"
        }
        destination = {
          server    = "https://kubernetes.default.svc"
          namespace = "argocd"
        }
        syncPolicy = {
          automated = {
            prune    = true
            selfHeal = true
          }
        }
      }
    }
  })]

  depends_on = [kubernetes_secret_v1.in_cluster]
}
