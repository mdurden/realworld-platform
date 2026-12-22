# realworld-platform

Infrastructure, delivery pipeline and operations for the
[RealWorld "Conduit"](https://github.com/gothinkster/realworld) application
on AWS.

This repository is the entry point for the solution. It is one of three
repositories:

| Repository | Contents |
|---|---|
| **`realworld-platform`** (this repo) | Terraform, Argo CD GitOps config, Helm chart, platform pipelines, docs |
| [`conduit-api`](https://github.com/mdurden/conduit-api) (fork of `node-express-realworld-example-app`) | Express + Prisma API, Dockerfile, CI (tests, smoke suite, image, perf gate) |
| [`conduit-web`](https://github.com/mdurden/conduit-web) (fork of `react-redux-realworld-example-app`) | React SPA served by unprivileged nginx, CI (build, image, container smoke test) |

Why three repositories rather than one:
[ADR 0007](docs/adr/0007-repository-layout.md).

Start with [docs/architecture.md](docs/architecture.md) for the diagram and the
request, deploy and data flows. Decisions and their trade-offs are in
[docs/adr/](docs/adr/), the honest list of what is missing is in
[docs/known-gaps.md](docs/known-gaps.md), and alert response is in
[docs/runbook.md](docs/runbook.md). Screenshots of the dev environment running
(pipelines, Argo CD, Grafana, CloudWatch Logs, the app) are in
[docs/evidence.md](docs/evidence.md).

## What you get

- **Three tiers, three AZs.** A public ALB (TLS 1.3, ACM certificate) in public
  subnets. EKS pods (React/nginx and Node API) in private subnets. RDS
  PostgreSQL and ElastiCache Valkey in isolated database subnets with no route
  to the internet.
- **Everything as code.** Terraform for AWS (VPC, EKS, RDS, ElastiCache,
  Backup, ECR, IAM, CloudWatch, Route 53/ACM). Argo CD for everything inside
  the cluster. One Terraform apply produces a working environment that pulls
  the rest from Git.
- **Continuous delivery.** A merge to `main` of either app repo tests, scans and
  pushes an immutable image. It commits the new tag to this repo, Argo CD rolls
  it out to dev, and CI verifies the rollout with smoke tests and a k6 load test
  compared against the last good baseline. Prod is a reviewed pull request
  (`promote.yml`).
- **Security.** No static AWS keys anywhere: GitHub OIDC for CI and EKS Pod
  Identity for workloads, each role scoped to one service account. Secrets live
  in Secrets Manager (RDS master password managed and rotated by RDS) and reach
  pods through External Secrets. Encryption at rest with KMS and in transit
  (TLS to the ALB, RDS `force_ssl`, Valkey TLS + AUTH). Default-deny
  NetworkPolicies, Pod Security "restricted", non-root read-only containers,
  and Trivy gates.
- **Resilience.** Multi-AZ node groups with zone spread, PDBs, HPAs and the
  Cluster Autoscaler. RDS Multi-AZ and a Valkey replica in prod. Daily AWS
  Backup of RDS, EBS volumes and the S3 results bucket, kept 35 days in prod,
  on top of RDS point-in-time recovery.
- **Observability.** Prometheus + Grafana (dashboards as code, CloudWatch data
  source for RDS/ElastiCache). Alertmanager → SNS. Fluent Bit → CloudWatch Logs
  with structured JSON access logs. EKS control-plane, VPC flow, ALB access and
  RDS logs.

## Repository layout

```
terraform/
  bootstrap/            state bucket + KMS key (local state, run once)
  global/               account-wide: ECR, GitHub OIDC + CI roles, perf-results bucket
  modules/              network, eks, data, backup, observability, platform
  stacks/environment/   composes the modules into one environment
  envs/{dev,prod}/      thin roots: sizing and HA choices per environment
gitops/
  bootstrap/            what the Argo CD root app syncs: AppProjects + ApplicationSets
  addons/<name>/        Helm values per add-on (values.yaml, values-<env>.yaml)
  cluster-config/       small chart: default gp3 StorageClass tagged for AWS Backup
  apps/conduit/         per-environment app values; CI writes image tags here
charts/conduit/         Helm chart for the application (api, web, ingress, secrets,
                        migrations, network policies, monitoring, dashboard)
.github/workflows/      terraform, gitops-validate, update-image-tag (reusable), promote
docs/                   architecture, ADRs, runbook, known gaps
```

## Setup

### Prerequisites

- An AWS account and an admin session for the one-time steps (`aws sts get-caller-identity` works).
- Optional: a public Route 53 hosted zone in that account (e.g. `example.com`).
  With one, the app gets `https://conduit-dev.<zone>` with an ACM certificate
  and a DNS record managed by external-dns. Without one, leave
  `hosted_zone_name` empty: the app is served over plain HTTP on the load
  balancer's own `*.elb.amazonaws.com` name (see [known gaps](docs/known-gaps.md)).
- Terraform >= 1.10, AWS CLI v2, kubectl, Helm (only for local validation).
- A GitHub account or organization holding the three repositories.

### 1. Forks and placeholders

1. Fork `gothinkster/node-express-realworld-example-app` as `conduit-api` and
   `gothinkster/react-redux-realworld-example-app` as `conduit-web`, and push
   the `devops-platform` branch of each to `main`.
2. Create `realworld-platform` from this directory.
3. The repositories live under the GitHub account `mdurden`. If you fork them
   into another account, replace `mdurden` with that account in both app
   repos' `.github/workflows/ci.yml` (`uses: mdurden/realworld-platform/...`),
   in the `org.opencontainers.image.source` label of both Dockerfiles, in the
   `sourceRepos` of `gitops/bootstrap/00-projects.yaml`, and in the repository
   links in all three READMEs.
4. If `realworld-platform` is private, allow the app repos to use its
   workflows: *Settings → Actions → General → Access → Accessible from
   repositories owned by the user*. Without this, the app repos cannot call
   `update-image-tag.yml`.

### 2. State bucket (once per account)

```bash
make bootstrap                     # creates conduit-tfstate-<account-id> (versioned, KMS, TLS-only)
```

All other stacks use this bucket with S3 native locking (`use_lockfile`), so no
DynamoDB table is needed.

### 3. Global stack

```bash
echo 'github_owner = "<your-github-account>"' > terraform/global/terraform.tfvars
# If GitHub sends immutable OIDC subjects ("use_immutable_subject": true in
# gh api repos/<owner>/realworld-platform/actions/oidc/customization/sub),
# also pin the numeric owner ID. CI passes the same value automatically.
echo "github_owner_id = $(gh api users/<your-github-account> --jq .id)" >> terraform/global/terraform.tfvars
make plan apply ENV=global
make output ENV=global             # role ARNs, ECR registry, perf bucket
```

### 4. GitHub configuration

**`realworld-platform`** repository:

| Kind | Name | Value |
|---|---|---|
| Variable | `TF_STATE_BUCKET` | `conduit-tfstate-<account-id>` |
| Variable | `HOSTED_ZONE_NAME` | e.g. `example.com`; leave unset if you have no domain |
| Variable | `AWS_TF_PLAN_ROLE_ARN` | output `tf_plan_role_arn` |
| Variable | `AWS_TF_APPLY_ROLE_ARN` | output `tf_apply_role_arn` |
| Variable | `PROD_DEPLOYED` | `true` once prod has been applied; until then the nightly drift check covers global and dev only |
| Variable | `HUMAN_ADMIN_ROLE_ARNS` | optional JSON map of extra cluster admins, e.g. `{"me":"arn:aws:iam::<account>:user/me"}`; keep it equal to `human_admin_role_arns` in your local tfvars |
| Environments | `dev`, `prod` | `prod` with required reviewers; restrict both to `main` |

**`conduit-api` and `conduit-web`** repositories:

| Kind | Name | Value |
|---|---|---|
| Variable | `AWS_CI_ROLE_ARN` | output `ci_role_arn` |
| Variable | `GITOPS_APP_CLIENT_ID` | client ID of the GitHub App below |
| Secret | `GITOPS_APP_PRIVATE_KEY` | private key of the GitHub App below |
| Variable | `DEV_BASE_URL` (api only) | `https://conduit-dev.<zone>`, or without a domain the output of `make app-url ENV=dev` (set after the first dev deploy) |
| Variable | `PERF_RESULTS_BUCKET` (api only) | output `perf_results_bucket` |

**GitHub App for GitOps commits:** create an app with *Contents: read and
write* and install it on `realworld-platform` only. App tokens are short-lived
and scoped to that one repository. Unlike `GITHUB_TOKEN`, their pushes trigger
workflows, so `gitops-validate` runs on every tag bump.

### 5. Environments

```bash
cp terraform/envs/dev/terraform.tfvars.example terraform/envs/dev/terraform.tfvars   # edit
make plan apply ENV=dev            # ~25 min: VPC, EKS, RDS, Valkey, Backup, Argo CD
make kubeconfig ENV=dev
kubectl get applications -n argocd # add-ons sync first, then conduit
make app-url ENV=dev               # https://conduit-dev.<zone>, or http://<alb>.elb.amazonaws.com without a domain
```

After the first apply, CI owns changes: a PR plans every stack, and a merge
to `main` applies global and dev, then prod after approval. `ENV=prod` works
the same way locally.

The conduit chart renders only when both image tags are set, so until both
app pipelines have deployed, the conduit Application shows a ComparisonError
("image tag is required (set by CI)") and there is no load balancer yet. For
the first deploy:

1. Push to `main` in `conduit-web` (or run its workflow on `main`) and wait for
   its "deploy to dev" job.
2. Do the same in `conduit-api`. Its "verify dev" job fails on this first run
   because `DEV_BASE_URL` is not set yet.
3. Once the ALB has an address, set `DEV_BASE_URL` from `make app-url ENV=dev`
   and re-run the failed job (`gh run rerun <run-id> --failed`).

If "deploy to dev" fails at "Get GitOps token" with *Not Found*, the GitHub App
is not installed on `realworld-platform`.

### 6. Access

```bash
make argocd ENV=dev                # http://localhost:8080   (make argocd-password ENV=dev)
make grafana ENV=dev               # http://localhost:3000   (make grafana-password ENV=dev)
```

Neither UI is exposed publicly. Access is `kubectl port-forward`, which is
gated by EKS access entries (IAM).

### Teardown

Two levels, in this order; each step depends on the one before it.

- **Park** (steps 1–2): removes the environments, which is where the cost is.
  The global stack and the state bucket stay: ECR images, the CI roles, the
  performance baselines and all Terraform state. They cost about USD 1 per
  month (mostly the state bucket's KMS key). Rebuild with
  [Rebuild after parking](#rebuild-after-parking).
- **Remove everything** (steps 1–6): nothing of the project is left in the
  account.

1. **Stop CI from touching AWS.** Otherwise the nightly drift check fails
   every weekday, and a push to an app repository tries to deploy. Cancel any
   run still waiting at `apply prod`.
   ```bash
   gh workflow disable terraform.yml -R <owner>/realworld-platform
   gh workflow disable ci.yml -R <owner>/conduit-api
   gh workflow disable ci.yml -R <owner>/conduit-web
   ```
2. **Destroy the environments.**
   ```bash
   make destroy ENV=prod     # only if prod was applied; it has deletion protection: set deletion_protection = false and apply first
   make destroy ENV=dev
   ```
   Before `terraform destroy`, `destroy` removes the AWS resources that
   controllers in the cluster created outside Terraform: it stops Argo CD (so
   self-heal cannot recreate anything), deletes the Ingress (the load balancer
   controller then deletes the ALB and its DNS record) and deletes the
   Prometheus and Alertmanager volumes. Otherwise the ALB blocks VPC deletion
   and the EBS volumes are orphaned. After `terraform destroy` it deletes the
   log groups RDS creates for its exported logs. The environment is now
   parked; stop here to keep the option of a rebuild.
3. **Destroy the global stack** (remove everything only).
   ```bash
   make destroy ENV=global
   ```
   This first force-deletes the ECR repositories (with their images) and
   empties the versioned perf-results bucket, which Terraform cannot delete
   otherwise. It also removes the GitHub OIDC roles, so CI can no longer reach
   the account.
4. **Delete the state bucket**, only if nothing will be rebuilt in this
   account. It has `prevent_destroy`, so Terraform will not delete it, and it
   holds the state of every other stack, so it goes last.
   ```bash
   make destroy-bootstrap    # empties and deletes the bucket, schedules its KMS key for deletion (7 days)
   ```
5. **Remove the operator's access**, in the console as root: the IAM user
   used for the steps above and its access keys. Make sure root has MFA and no
   access key.
6. **Check for leftovers** the next day: the bill should show no new charges,
   and nothing should still carry the project tag.
   ```bash
   aws resourcegroupstaggingapi get-resources --region us-east-1 \
     --tag-filters Key=project,Values=conduit --query 'ResourceTagMappings[].ResourceARN'
   ```
   KMS keys scheduled for deletion are listed until their waiting period ends,
   and cost nothing in the meantime.

### Rebuild after parking

From a parked state (teardown steps 1–2 only), about 30 minutes:

```bash
make plan apply ENV=dev            # ~25 min; uses terraform/envs/dev/terraform.tfvars, which is not in Git: keep it
make kubeconfig ENV=dev
kubectl get applications -n argocd # add-ons sync first, then conduit with the image tags already in values-dev.yaml
make app-url ENV=dev               # repeat until it prints http://<alb>.elb.amazonaws.com

gh variable set DEV_BASE_URL -R <owner>/conduit-api --body "http://<alb>.elb.amazonaws.com"
gh workflow enable terraform.yml -R <owner>/realworld-platform
gh workflow enable ci.yml -R <owner>/conduit-api
gh workflow enable ci.yml -R <owner>/conduit-web
```

What differs from before:

- The ALB gets a new name, so the app URL changes. That is why `DEV_BASE_URL`
  is set again.
- The database and cache start empty: the migration job creates the schema,
  but users and articles from before are gone.
- The Argo CD and Grafana admin passwords are new (`make argocd-password`,
  `make grafana-password`).

The images are still in ECR, so nothing has to be rebuilt. Do not re-run an app
pipeline on the same commit to test the rebuild: tags are immutable, and the
rebuilt image would not match the one already pushed. Open the app URL
instead. The next push to an app repository runs the full deploy, smoke test
and performance check against the new environment.

Rough cost of dev when running: EKS control plane, one NAT gateway, an ALB,
3 spot `t3.medium` nodes, and `db.t4g.micro` / `cache.t4g.micro`. That comes to
about USD 200–300 per month, so tear it down when idle. Prod at the configured
sizes costs several times that.

## Delivery pipeline

```
conduit-api / conduit-web  (push to main)
  ├─ test      lint · unit tests · build · migrate · smoke suite (Hurl) · RealWorld spec*  [api]
  │            build · container smoke test (healthz, SPA routing, headers)                [web]
  ├─ image     docker build → Trivy (fail on HIGH/CRITICAL, fixable) → push to ECR (immutable, tag = git SHA)
  ├─ deploy    reusable update-image-tag.yml → commit tag to gitops/apps/conduit/values-dev.yaml
  │            Argo CD syncs: ExternalSecret → migration Job (hook) → rolling update behind the ALB
  └─ verify    wait until /version reports the new SHA → smoke suite → k6 load test
               → compare p95 and error rate with the median of the last 5 passing runs
                 → fail on regression, otherwise add this run to that window               [api]

realworld-platform
  ├─ terraform.yml        PR: fmt · validate · tflint · checkov · plan per stack (in job summary)
  │                       main: apply global + dev → approval → apply prod; nightly drift check (deployed stacks)
  ├─ gitops-validate.yml  helm lint/template for every environment · kubeconform (with CRD schemas)
  └─ promote.yml          copy dev image tags to prod values → pull request → merge = prod deploy
```

\* The RealWorld spec suite runs on every build but only reports its result: the
upstream API implements an older spec revision. The blocking gate is the smoke
suite (`conduit-api/tests/smoke/api.hurl`). See [known gaps](docs/known-gaps.md).

The performance gate flags a regression when p95 latency is more than 20% *and*
more than 25 ms slower than the baseline (the median of the last 5 passing
runs), or when the error rate exceeds 1%.
Both conditions are needed so that a 3 ms to 4 ms change on a fast endpoint
does not fail a build. Each run's results are kept in S3 for trending. See
`conduit-api/perf/`.

The load runs from a GitHub-hosted runner, so each run also measures a control
endpoint (`GET /version`, no database or cache work) and endpoints are compared
on p95 minus the control p95. That cancels the runner-to-AWS network distance,
which varies between runs: before this, a constant +27 ms on every endpoint
failed the gate although the code had not changed. The baseline is a median
over several runs for the same reason: with a single-run baseline, one noisy
run (login, +27 ms, passed on re-run) was enough to fail the gate. Only runs
with the same load profile are compared, and a failed run never joins the
window. To accept a deliberate slowdown, delete `conduit-api/dev/baselines.json`
in the perf bucket; the next run starts a new window.

## Design decisions (summary)

| Decision | Why | ADR |
|---|---|---|
| Argo CD with the cluster Secret as the Terraform→GitOps bridge | Git holds no account-specific values; one cluster Secret carries them | [0001](docs/adr/0001-gitops-bridge.md) |
| EKS Pod Identity instead of IRSA | No OIDC provider per cluster, simpler trust policies, roles reusable across clusters | [0002](docs/adr/0002-pod-identity.md) |
| External Secrets + Secrets Manager; RDS-managed master password | No secret in Git, Terraform variables or CI; rotation handled by RDS | [0003](docs/adr/0003-secrets.md) |
| Image tags in Git, promotion by pull request | Every deploy is a reviewed, revertible commit; prod never builds | [0004](docs/adr/0004-promotion.md) |
| Prometheus/Grafana in-cluster, logs in CloudWatch | Metrics need PromQL and dashboards as code; logs need to outlive the cluster | [0005](docs/adr/0005-observability.md) |
| One stack composed by thin per-env roots | Dev and prod differ only in explicit sizing/HA inputs, never in structure | [0006](docs/adr/0006-terraform-layout.md) |
| Separate repos for each app and for the platform | Deploy config is versioned apart from code; app CI can change only image tags | [0007](docs/adr/0007-repository-layout.md) |

## Known gaps

See [docs/known-gaps.md](docs/known-gaps.md). The most important gaps:

- The Terraform apply role has `AdministratorAccess`.
- The EKS API endpoint is public, though restricted by CIDR.
- The app connects as the RDS master user.
- This is a single AWS account, not one account per environment.
