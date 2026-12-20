# 0006. Terraform layout: bootstrap, global, one composed stack, thin env roots

Status: accepted

## Decision

```
bootstrap/          local state; S3 bucket + KMS key for all other state
global/             account-wide resources shared by environments (ECR, OIDC, CI roles)
modules/*           single-purpose modules
stacks/environment  composition of the modules = "one environment"
envs/dev, envs/prod roots that call the stack with explicit sizing and HA inputs
```

- One state file per root, in the same bucket under different keys, with S3
  native locking.
- Environments differ only through inputs that are visible in `envs/*/main.tf`
  (NAT per AZ, interface endpoints, Multi-AZ, instance classes, retention,
  deletion protection). Their structure cannot diverge.
- Community modules (`vpc`, `eks`, `eks-pod-identity`) are pinned to minor
  versions. Provider versions are pinned by `.terraform.lock.hcl` once
  initialised.

## Alternatives considered

- **Workspaces.** These hide which environment you are in and push
  differences into conditionals.
- **Terragrunt.** It would remove the small amount of duplication in
  `envs/*/providers.tf`, but it is another tool to learn and audit. Not worth
  it at two environments.

## Consequences

- The global stack is shared, so a change to ECR or CI roles affects all
  environments. It is applied first in the pipeline.
- The `envs/*` roots configure the Kubernetes and Helm providers from the
  cluster they create. A first apply therefore needs the EKS module to finish
  before the platform module is planned. `depends_on` and provider `exec` auth
  handle this. A cluster replacement should be done in two steps (see the
  runbook).
