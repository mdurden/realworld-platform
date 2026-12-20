# 0001. Argo CD, bootstrapped by Terraform through the cluster Secret

Status: accepted

## Context

Some in-cluster configuration depends on values that exist only after
Terraform runs: the VPC ID, the ACM certificate ARN, Secrets Manager names,
the SNS topic ARN and the log group name. There are three common ways to pass
them in:

1. Terraform installs everything with the Helm provider. This is simple, but
   every app deploy becomes a Terraform apply, and drift inside the cluster is
   invisible between applies.
2. Terraform writes values files and commits them to Git. Git then contains
   account-specific values, and Terraform needs write access to Git.
3. Terraform registers the cluster with Argo CD and puts those values on the
   registration as labels and annotations. ApplicationSets read them with the
   cluster generator. This is the "GitOps Bridge" pattern.

## Decision

Option 3. Terraform installs only Argo CD, the in-cluster cluster Secret, and
a root Application for `gitops/bootstrap`. Everything else is an ApplicationSet
that runs on every cluster labelled with an `environment`.

## Consequences

- One Git tree serves every environment. Adding an environment means adding a
  Terraform root, with no Git changes.
- Argo CD continuously reconciles add-ons and the app, and its UI shows drift.
- Terraform no longer manages anything inside the cluster beyond Argo CD.
  `terraform destroy` therefore has to delete the controller-created AWS
  resources first: the ALB, DNS records and EBS volumes. `make destroy` does
  this.
- Argo CD is upgraded by Terraform, not by itself. See known gaps.
