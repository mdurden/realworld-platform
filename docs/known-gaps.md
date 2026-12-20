# Known gaps

These are the compromises in this solution, with the reason for each and what
I would do next. They are ordered roughly by risk.

## Security

| Gap | Why it is like this | Next step |
|---|---|---|
| **The Terraform apply role has `AdministratorAccess`.** | The stacks create IAM roles, KMS keys, EKS and VPCs, so a least-privilege policy is long and changes with every module upgrade. The role can be assumed only from the `dev` and `prod` GitHub environments (OIDC `sub` condition), and `prod` requires a reviewer. | Generate a scoped policy from CloudTrail (IAM Access Analyzer policy generation) after a few applies. Add a permissions boundary that every created role must carry. Split the role per environment. |
| **Single AWS account for everything.** | The exercise uses one personal account. | Use AWS Organizations with separate accounts for shared services (ECR, state), dev and prod, plus SCPs. Prod credentials then cannot touch dev, and the blast radius ends at an account boundary. |
| **The EKS public endpoint is enabled; the default CIDR is `0.0.0.0/0`.** | GitHub-hosted runners need the API for the Helm and Kubernetes providers, and their IPs are not stable. Authentication is still IAM plus access entries, and the private endpoint is also on. | Set `eks_public_access_cidrs` to office or VPN ranges, and run Terraform from self-hosted runners in the VPC (or CodeBuild) with the public endpoint off. |
| **The app connects as the RDS master user.** | RDS manages and rotates the master secret, so no password is ever handled by people. A separate user needs a bootstrap step that creates it with a password. | Create a `conduit_app` role with DML-only grants in a migration. Store its password in Secrets Manager with a rotation Lambda, or use IAM database authentication with a Pod Identity role. Keep the master for migrations only. |
| **`sslmode=require` does not verify the server certificate.** | Prisma needs the RDS CA bundle as a file to use `verify-full`. | Add the RDS global bundle to the image and use `sslmode=verify-full&sslrootcert=...`. |
| **Some Checkov checks are suppressed.** | Each suppression has a written reason: policy-wide ones in `.checkov.yaml`, resource-specific ones as `#checkov:skip` comments on the resource. Most are settings Checkov cannot evaluate because they vary by environment (Multi-AZ, deletion protection, cache failover are on in prod and off in dev). Two point at gaps in this table. | Review the suppressions when Checkov is upgraded, and remove each one when its gap is closed. |
| **`JWT_SECRET` and the Valkey AUTH token are in Terraform state.** | Terraform generates them. The state bucket is KMS-encrypted and only the CI roles can read it. | Generate them in Secrets Manager (`aws_secretsmanager_secret_rotation` or `ephemeral` resources), so Terraform only references them. |
| **Argo CD AppProjects allow any source repo (`sourceRepos: "*"`).** | Add-on charts come from several Helm repositories, and listing them is maintenance work. | Pin `sourceRepos` to the platform repo and the seven chart repositories. |
| **Without a domain, the app is served over plain HTTP.** | The stack supports running without a Route 53 zone (`hosted_zone_name = ""`) for accounts that have none. Then there is no ACM certificate, so the ALB listens on port 80 only and login tokens cross the internet unencrypted. The HTTPS path (ACM, redirect, TLS 1.3 policy, external-dns) is unchanged when a zone is set. | Register or delegate a domain and set `hosted_zone_name`; the next apply adds the certificate and HTTPS. Do not run prod without a domain. |
| **No WAF on the ALB.** | Cost and tuning effort. The chart already accepts `ingress.wafAclArn`. | Use AWS WAF managed rule groups (common, known bad inputs, IP reputation) plus a rate-based rule, in count mode first. |
| **No image signing or admission policy.** | Tags are immutable and come only from CI, but nothing in the cluster enforces that. | Sign images with cosign in CI and enforce signatures, and "no `:latest`", "must come from our ECR", with Kyverno or Sigstore policy-controller. |
| **No runtime threat detection or audit alerting.** | Out of scope for the time box. | Enable GuardDuty EKS Runtime Monitoring and alert on access-entry and IAM changes through CloudTrail and EventBridge. |

## Reliability and operations

| Gap | Why | Next step |
|---|---|---|
| **No automatic restart after secret rotation.** | ESO updates the Kubernetes Secret, but env vars are read at start. | Install Stakater Reloader, or have ESO annotate the Deployment with a hash of the Secret. |
| **Argo CD is not self-managed.** | Terraform installs and upgrades it, which keeps bootstrap simple and avoids Argo CD pruning itself. | Hand Argo CD to an Application after bootstrap, with `ignoreDifferences` on Terraform-owned fields. |
| **Single region.** | RTO/RPO targets were not given. Multi-AZ covers the common failure. | Copy AWS Backup recovery points to a second region (the `copy_action` input exists). Restore there is "apply the stack in region B and restore RDS", which takes hours. If that RTO is too long, use Aurora Global Database and Route 53 failover. |
| **Database restores are not rehearsed automatically.** | A restore test needs a scheduled job and a verification query. | Restore the latest recovery point into a scratch instance weekly (AWS Backup restore testing), run a row-count check, and delete it. |
| **Perf testing runs on shared dev.** | Dev is the only environment with production-like topology. Noise is reduced by comparing p95 with both a relative and an absolute threshold. | Use an ephemeral, isolated perf environment or a dedicated node pool, run several k6 runs and compare medians, and gate on per-endpoint p95. |
| **Prometheus is a single replica in dev, without long-term storage.** | Cost. Prod runs two replicas. | Add `remoteWrite` to Amazon Managed Prometheus or Thanos for retention beyond 30 days and a global view. |
| **Alert notifications are raw SNS emails.** | SNS is the lowest common denominator. | Add a Slack or PagerDuty receiver in Alertmanager, and a message template with the summary, the runbook link and a dashboard link. |
| **No SLOs.** | Alerts are on symptoms with fixed thresholds. | Define availability and latency SLOs and alert on burn rate (multi-window). |
| **Spot instances in dev.** | Cost. Node interruption is handled by PDBs and multiple replicas. | Add the AWS Node Termination Handler (or the EKS-native Spot handling) to drain on interruption notices. Karpenter would also replace the Cluster Autoscaler here. |

## Delivery

| Gap | Why | Next step |
|---|---|---|
| **Prod promotion PRs opened with `GITHUB_TOKEN` do not trigger workflows.** | This is a GitHub rule to prevent loops. `gitops-validate` therefore does not run on the promotion PR automatically. | Open the PR with the GitHub App token, as the tag bump does, or re-run checks from the PR. |
| **The API does not conform to the current RealWorld spec.** | The upstream implementation targets an older spec revision: error bodies differ (e.g. no `errors.article: ["forbidden"]`), profile images default to a placeholder URL instead of `null`, and some status codes differ. The first CI run showed this. Fixing the upstream app is outside a DevOps brief that says the app is not evaluated. The suite still runs on every build, as a report in the job summary. The blocking gate is our own smoke suite (`tests/smoke/api.hurl`), which also runs against dev after each deploy. | Fix the app file by file until the spec passes, then make the spec step blocking again (remove `continue-on-error`). |
| **Helm rendering and Docker builds were not run locally; nothing has been applied to AWS.** | Terraform passes `fmt` and `validate` locally for every root and module (`make validate`). The development machine had no Helm or Docker, so chart rendering and image builds were first exercised in CI. No `plan` or `apply` has run against a real account. | `gitops-validate.yml` (helm lint, template, kubeconform) and the app pipelines are the first gate. The first `make plan apply ENV=dev` is the real test of the Terraform. |
| **The frontend toolchain is outdated.** | The upstream React app uses react-scripts 1.x and needs `--openssl-legacy-provider` on Node 22. Its `npm audit` findings are build-time only, but they exist. | Migrate the build to Vite. The runtime image is static files on Alpine nginx, so the runtime attack surface is unaffected. |
| **No preview environments per PR.** | Cost and time. | Use an ApplicationSet pull-request generator with a namespace per PR on the dev cluster and a shared database with per-PR schemas. |
