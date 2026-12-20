# 0002. EKS Pod Identity instead of IRSA

Status: accepted

## Context

Controllers (LBC, ExternalDNS, ESO, Cluster Autoscaler, Fluent Bit, Grafana,
Alertmanager) and the EBS CSI driver need AWS permissions. IRSA requires one
IAM OIDC provider per cluster. Each role's trust policy also embeds the
cluster's OIDC issuer URL, so roles cannot be reused across clusters and must
be rewritten when a cluster is replaced.

## Decision

Use EKS Pod Identity (the `eks-pod-identity-agent` add-on, plus
`aws_eks_pod_identity_association` for each namespace/service account). One
role per controller, each with a least-privilege policy from the
`terraform-aws-modules/eks-pod-identity` module or a narrow custom one.

## Consequences

- Trust policies name only `pods.eks.amazonaws.com`. Which pod gets which role
  is defined by the association in the EKS API.
- No OIDC provider to manage per cluster. Roles carry session tags such as
  cluster name, namespace and service account, which can be used in conditions.
- The binding lives in Terraform, not in a service account annotation. A
  service account name that does not match the Helm values fails without an
  obvious error. The add-on values therefore pin each service account name
  explicitly, with a comment.
