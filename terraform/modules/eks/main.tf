# EKS cluster with one managed node group per availability zone.
#
# One group per AZ (rather than one group spanning all AZs) lets the Cluster
# Autoscaler add a node in the AZ where a pending pod's EBS volume lives;
# --balance-similar-node-groups keeps the groups even.
#
# Workload AWS access uses EKS Pod Identity. IMDSv2 with a hop limit of 1
# (module default) stops pods from borrowing the node role.

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.30"

  name               = var.name
  kubernetes_version = var.kubernetes_version

  vpc_id     = var.vpc_id
  subnet_ids = var.private_subnet_ids

  # API endpoint: reachable privately from the VPC, and publicly only from
  # the listed CIDRs (GitHub-hosted runners need it for Terraform/Argo CD
  # bootstrap; see docs/known-gaps.md).
  endpoint_private_access      = true
  endpoint_public_access       = true
  endpoint_public_access_cidrs = var.public_access_cidrs

  # Kubernetes secrets are envelope-encrypted with a module-managed KMS key.
  encryption_config = {
    resources = ["secrets"]
  }
  # Name the key administrators explicitly. The module's default is "whoever
  # runs Terraform", which made the key policy differ between the apply role,
  # the plan role and a person's local run: a diff on every plan, and a false
  # alarm from the nightly drift check.
  kms_key_administrators = values(var.admin_principal_arns)

  enabled_log_types                      = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
  cloudwatch_log_group_retention_in_days = var.log_retention_days

  authentication_mode = "API"

  # Access is granted explicitly (no implicit admin for whoever ran apply).
  enable_cluster_creator_admin_permissions = false
  access_entries = merge(
    {
      for name, arn in var.admin_principal_arns : "admin-${name}" => {
        principal_arn = arn
        policy_associations = {
          admin = {
            policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
            access_scope = { type = "cluster" }
          }
        }
      }
    },
    {
      for name, arn in var.viewer_principal_arns : "viewer-${name}" => {
        principal_arn = arn
        policy_associations = {
          view = {
            policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminViewPolicy"
            access_scope = { type = "cluster" }
          }
        }
      }
    }
  )

  addons = {
    vpc-cni = {
      before_compute = true
      configuration_values = jsonencode({
        # Enforce Kubernetes NetworkPolicy with the VPC CNI's eBPF agent.
        enableNetworkPolicy = "true"
        env = {
          # /28 prefixes per ENI slot: far higher pod density per node.
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
    eks-pod-identity-agent = {
      before_compute = true
    }
    kube-proxy = {}
    coredns = {
      configuration_values = jsonencode({
        replicaCount = 2
      })
    }
    aws-ebs-csi-driver = {
      pod_identity_association = [{
        role_arn        = module.ebs_csi_pod_identity.iam_role_arn
        service_account = "ebs-csi-controller-sa"
      }]
    }
  }

  eks_managed_node_groups = {
    for idx, subnet in var.private_subnet_ids : "general-${idx}" => {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.node_instance_types
      capacity_type  = var.node_capacity_type
      subnet_ids     = [subnet]

      min_size     = var.node_min_per_az
      max_size     = var.node_max_per_az
      desired_size = var.node_min_per_az

      labels = {
        "workload-class" = "general"
      }

      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 50
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }

      update_config = {
        max_unavailable = 1
      }
    }
  }

  tags = var.tags
}

module "ebs_csi_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                      = "${var.name}-ebs-csi"
  attach_aws_ebs_csi_policy = true

  tags = var.tags
}
