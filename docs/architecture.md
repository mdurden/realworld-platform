# Architecture

## Runtime (one environment, one region, three AZs)

```mermaid
flowchart TB
  user([User browser])
  r53["Route 53<br/>conduit.#60;zone#62;"]
  acm[ACM certificate]

  subgraph vpc["VPC 10.x.0.0/16 (3 AZs)"]
    direction TB
    subgraph public["Public subnets"]
      alb[ALB<br/>TLS 1.3 · HTTP→HTTPS<br/>access logs → S3]
      nat[NAT gateway<br/>1 in dev · 1 per AZ in prod]
    end

    subgraph private["Private subnets: EKS managed node groups (1 per AZ)"]
      direction TB
      subgraph ns_app["namespace conduit (PSA restricted, default-deny NetworkPolicy)"]
        web[web: nginx + React<br/>HPA · PDB · zone spread]
        api[api: Node/Express + Prisma<br/>HPA · PDB · zone spread]
        mig[[migration Job<br/>Argo CD Sync hook, wave -1]]
        es[ExternalSecret]
      end
      subgraph ns_plat["platform namespaces"]
        argocd[Argo CD]
        lbc[AWS Load Balancer Controller]
        edns[ExternalDNS]
        eso[External Secrets Operator]
        ca[Cluster Autoscaler]
        fb[Fluent Bit]
        prom[Prometheus · Alertmanager · Grafana]
      end
    end

    subgraph data["Database subnets (no internet route)"]
      rds[(RDS PostgreSQL 16<br/>Multi-AZ in prod · force_ssl)]
      valkey[(ElastiCache Valkey<br/>TLS + AUTH · replica in prod)]
    end

    vpce["VPC endpoints<br/>S3 gateway · ECR, STS, Logs,<br/>Secrets Manager (prod)"]
  end

  sm[Secrets Manager<br/>RDS-managed master secret<br/>app secret]
  ecr[ECR<br/>immutable tags · scan on push]
  cw[CloudWatch<br/>container logs · RDS/cache metrics · alarms]
  sns[SNS alerts]
  backup[AWS Backup<br/>daily · 35 d in prod]
  gh[GitHub<br/>realworld-platform]

  user -->|HTTPS| r53 --> alb
  acm -.-> alb
  alb -->|/| web
  alb -->|/api, /version| api
  api -->|5432 TLS| rds
  api -->|6379 TLS| valkey
  mig --> rds
  eso -->|Pod Identity| sm
  eso --> es
  lbc -.manages.-> alb
  edns -.manages.-> r53
  argocd -->|pull| gh
  fb --> cw
  prom -->|Alertmanager| sns
  prom -.CloudWatch data source.-> cw
  cw -->|alarms| sns
  backup -.snapshots.-> rds
  private -.image pull.-> vpce -.-> ecr
  private --> nat
```

### Request path

1. Route 53 (records owned by ExternalDNS) resolves to the ALB. The ALB
   terminates TLS with the ACM certificate and redirects HTTP to HTTPS.
2. Ingress paths: `/api/*` and `/version` go to the API Service; everything
   else goes to the web Service. Targets are pod IPs (`target-type: ip`), so
   traffic skips the NodePort hop. Pod readiness gates make a rollout wait
   until the ALB reports the new pod healthy.
3. The API reaches PostgreSQL over TLS (`rds.force_ssl=1`). It reaches Valkey
   over TLS with an AUTH token and uses it as a fail-open cache: when the cache
   is down, requests go to the database.

### Network isolation

| Layer | Control |
|---|---|
| Subnets | Public: ALB and NAT only. Private: nodes and pods. Database: RDS and Valkey, with a route table that has no internet route |
| Security groups | RDS and Valkey accept traffic only from the EKS node security group (pods share it; VPC CNI without security groups for pods) |
| NetworkPolicy (VPC CNI enforcement) | `conduit` namespace is default-deny in both directions. web accepts 8080 from the VPC CIDR (ALB). api accepts 3000 from the VPC CIDR and from `monitoring`. api egress only to DNS, 5432 and 6379 |
| Pods | Pod Security "restricted", non-root, read-only root filesystem, all capabilities dropped |
| Control plane | Private endpoint plus a CIDR-restricted public endpoint (see known gaps). Access through IAM access entries only |
| Egress | NAT gateway(s). In prod, interface endpoints keep ECR, STS, Logs and Secrets Manager traffic on the AWS network |

## Delivery

```mermaid
sequenceDiagram
  autonumber
  participant Dev as Developer
  participant App as conduit-api / conduit-web (GitHub Actions)
  participant ECR
  participant Ops as realworld-platform (Git)
  participant Argo as Argo CD (dev)
  participant Dev1 as dev environment
  participant S3 as perf results (S3)

  Dev->>App: merge to main
  App->>App: lint · unit tests · build · smoke suite (Hurl)
  App->>ECR: build image, Trivy gate, push tag = commit SHA (OIDC role)
  App->>Ops: commit the new image tag to values-dev.yaml (GitHub App token)
  Ops-->>Argo: poll (≤ 2 min)
  Argo->>Dev1: ExternalSecret → migration Job → rolling update
  App->>Dev1: poll /version until it reports the new SHA
  App->>Dev1: smoke suite (Hurl), then k6 load test
  App->>S3: fetch last 5 passing runs, compare p95 (median) + error rate
  alt regression
    App-->>Dev: workflow fails (job summary shows the comparison)
  else ok
    App->>S3: add run to the baseline window
  end
  Dev->>Ops: run promote.yml → PR copying dev tags to values-prod.yaml
  Dev->>Ops: review + merge → Argo CD (prod) syncs
```

Prod never builds anything. It runs the same immutable image tag that passed in dev.
Rollback is `git revert` of the tag commit. ECR keeps the last 100 images, so
recent tags stay available to roll back to.

## Terraform to GitOps hand-off

Terraform creates the AWS resources, installs Argo CD, and writes one Secret:
the Argo CD cluster registration for the cluster itself. Its annotations hold
everything Git must not hard-code: account ID, VPC ID and CIDR, ACM ARN, secret
names, SNS topic, log group, backup plan, and hostname. ApplicationSets use the
cluster generator to read these annotations into Helm values. The same Git tree
therefore serves dev and prod, and a new environment is one more Terraform root
(ADR [0001](adr/0001-gitops-bridge.md)).

Sync order inside the cluster:

| Wave | Resource |
|---|---|
| Argo CD root app | AppProjects and all ApplicationSets (`gitops/bootstrap`) |
| add-ons | cluster-config (StorageClass), LBC, ExternalDNS, ESO, metrics-server, Cluster Autoscaler, Fluent Bit, kube-prometheus-stack. Each retries until its CRDs and webhooks exist |
| conduit −3 / −2 | SecretStore, then ExternalSecret (renders `DATABASE_URL`, `JWT_SECRET`, `REDIS_URL`) |
| conduit −1 | Prisma `migrate deploy` Job (Sync hook, recreated each sync) |
| conduit 0 | Deployments, Services, Ingress, HPA, PDB, NetworkPolicies, monitoring |

## Identity

| Principal | Mechanism | Permissions |
|---|---|---|
| App repo CI | GitHub OIDC → `conduit-ci` (trusts `repo:<owner>/conduit-*:ref:refs/heads/main`) | ECR push to the two repos; read/write the perf results bucket |
| Platform PR plan | GitHub OIDC → `conduit-tf-plan` (PRs and main of `realworld-platform`) | ReadOnlyAccess, state read, KMS decrypt; EKS view access entry |
| Platform apply | GitHub OIDC → `conduit-tf-apply` (GitHub environments `dev` / `prod`) | AdministratorAccess (known gap); EKS cluster admin |
| GitOps tag commits | GitHub App installation token | contents:write on `realworld-platform` only |
| In-cluster controllers | EKS Pod Identity, one role per namespace/service account | Each role scoped to its own resources, e.g. ESO can read only the environment's app secret and its RDS master secret |
| Humans | EKS access entries (`authentication_mode = API`) | Admin or view policy per IAM role; no `aws-auth` ConfigMap |

## Data protection

| Data | Protection |
|---|---|
| PostgreSQL | Encrypted with the data-tier customer-managed KMS key (storage, Performance Insights, master secret). Automated backups with PITR (7 days in dev, 14 days in prod). AWS Backup daily snapshot (35 days in prod), with optional cross-region copy; off in dev because the provided account's SCP denies AWS Backup (see known gaps). Multi-AZ in prod. Deletion protection and a final snapshot in prod |
| Valkey | Cache only: rebuildable, so not backed up. TLS in transit; at rest with the data-tier KMS key |
| EBS (Prometheus, Alertmanager) | Encrypted gp3. The StorageClass tags volumes `backup-plan=<env>`, so AWS Backup snapshots them daily |
| S3 perf results | Versioned, KMS. Incomplete uploads aborted after 7 days. Included in the prod backup plan |
| Terraform state | Versioned S3 with KMS, TLS-only, noncurrent versions kept 90 days, `prevent_destroy` |
| Secrets | Secrets Manager, encrypted with the data-tier KMS key. External Secrets may decrypt with that key only. RDS rotates the master password. ESO refreshes on an interval |

Restore procedures are in the [runbook](runbook.md#restore-the-database).
