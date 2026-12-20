# 0003. Secrets: Secrets Manager + External Secrets; RDS-managed password

Status: accepted

## Decision

- The RDS master password is created and rotated by RDS
  (`manage_master_user_password`). Terraform never sees it, so it is not in
  state.
- Terraform generates `JWT_SECRET` and the Valkey AUTH token. It stores them
  with the connection endpoints in one app secret, `conduit/<env>/app`.
  These two values *are* in Terraform state, which is KMS-encrypted and
  restricted (see known gaps).
- External Secrets Operator uses a namespace-scoped `SecretStore` and Pod
  Identity to read the two secrets. It renders `DATABASE_URL` (URL-encoding the
  password), `JWT_SECRET` and `REDIS_URL` into a Kubernetes Secret that the API
  consumes with `envFrom`.
- No secrets in Git, Helm values, CI variables or images. CI authenticates with
  OIDC only.

## Consequences

- When RDS rotates the password, ESO updates the Kubernetes Secret within
  `refreshInterval`. Running pods keep the old environment until they restart,
  and connections that are already open keep working. New pods get the new
  password. Restarting pods automatically on secret change (Reloader, or a
  checksum annotation) is a known gap.
- The app uses the master user. A dedicated least-privilege DB user is a known
  gap.
