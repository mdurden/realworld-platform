# Runbook

Alerts link here via their `runbook` annotation. Commands assume
`make kubeconfig ENV=<env>` was run and that the context is `conduit-<env>`.

## First five minutes (any alert)

1. **What changed?** Most incidents follow a change.
   ```bash
   git -C realworld-platform log --since=6h --oneline -- gitops charts   # deploys / config
   kubectl -n argocd get applications                                     # Synced? Healthy?
   kubectl -n conduit get pods -o wide                                    # restarts, pending, zones
   ```
2. **Is it us or a dependency?** Open the Grafana *Conduit* dashboard (`make
   grafana`). The RED panels (rate, errors, duration by route) sit next to the
   RDS and ElastiCache panels, which come from CloudWatch. Check the CloudWatch
   alarms for `conduit-<env>-rds-*` and `conduit-<env>-cache-*`.
3. **Logs for one bad request.** Use CloudWatch Logs Insights on
   `/eks/conduit-<env>/containers`:
   ```
   fields @timestamp, kubernetes.pod_name, method, route, status, duration_ms
   | filter kubernetes.namespace_name = "conduit" and status >= 500
   | sort @timestamp desc | limit 50
   ```
4. **Roll back if a deploy is the suspect.** Revert the tag commit; do not
   debug forward under pressure.
   ```bash
   git -C realworld-platform revert <commit> && git -C realworld-platform push   # Argo CD syncs in ≤ 2 min
   ```

## api-down

`ConduitApiDown`: Prometheus has no healthy `conduit-api` target.

- `kubectl -n conduit get pods -l app.kubernetes.io/name=conduit-api`
  - **Pending:** run `kubectl describe pod`. Look for insufficient capacity
    (check the Cluster Autoscaler logs in `kube-system`), or a volume or AZ
    constraint.
  - **CrashLoopBackOff:** see [crashloop](#crashloop).
  - **Running but not Ready:** `/readyz` checks the database. Run
    `kubectl -n conduit logs deploy/conduit-api | tail`. A P1001 or ECONNREFUSED
    error means RDS: check the RDS console (failover in progress?) and the
    security group.
- If the pods are healthy but the target is down, the cause is scraping, not
  the app. Check the NetworkPolicy, which allows ingress from the `monitoring`
  namespace on 3000, and check the ServiceMonitor.
- To see what users see, check the ALB target group health in the EC2 console
  and `curl -sv https://<host>/version`.

## high-error-rate

`ConduitApiHighErrorRate`: more than 5% of requests returned 5xx for 5 minutes.

1. Use the dashboard to find the failing route.
2. Correlate with the last deploy (`git log`) and roll back if it matches.
3. If every route is failing, the cause is a dependency.
   - **Database:** check the RDS connections panel. Each pod opens at most
     `connection_limit=5` connections, so 5 × max replicas must stay below
     `max_connections`. If the HPA scaled out, raise `dbConnectionLimit` or the
     instance size.
   - **Secrets:** after an RDS password rotation, pods started before the
     rotation keep the old password in their environment and fail on new
     connections. Fix with `kubectl -n conduit rollout restart deploy/conduit-api`.
     See known gaps (no Reloader).
4. If only writes are failing, check RDS free storage (alarm
   `conduit-<env>-rds-storage-low`) and the database logs in CloudWatch
   (`/aws/rds/instance/conduit-<env>/postgresql`).

## high-latency

`ConduitApiHighLatency` (p95 > 500 ms for 10 minutes) or
`ConduitApiEventLoopLag`.

- **One route only:** most likely a slow query. RDS Performance Insights shows
  the top SQL. Queries slower than 500 ms are logged
  (`log_min_duration_statement`).
- **All routes, with event-loop lag:** the Node process is CPU-bound. Check the
  pod CPU panel and throttling. Has the HPA reached `maxReplicas`? Are nodes
  full?
- **All routes, with no lag:** the time is spent waiting on dependencies.
  Check RDS CPU, connections and read latency, and cache CPU and evictions.
  Valkey failing open shows up as more database load on `/api/tags`.
- Compare against the last perf baseline:
  `aws s3 cp s3://conduit-perf-results-<acct>/conduit-api/dev/baseline.json -`.

## crashloop

`ConduitPodsRestarting`: more than 2 restarts in 15 minutes.

```bash
kubectl -n conduit get pods
kubectl -n conduit logs <pod> --previous
kubectl -n conduit describe pod <pod> | sed -n '/Last State/,/Ready/p'
```

| Symptom | Cause |
|---|---|
| `JWT_SECRET must be set` | The ExternalSecret has not synced. Run `kubectl -n conduit get externalsecret` and check the ESO logs and the Pod Identity association |
| `OOMKilled` | The memory limit is too low for the load. Raise `api.resources.limits.memory` in `values-<env>.yaml` |
| Liveness probe failures, no logs | Event loop blocked for longer than the probe timeout. Treat it like high latency |
| Migration Job failed, app on the old version | Argo CD sync stops at wave −1. Run `kubectl -n conduit logs job/conduit-migrate`, fix the migration, and push a new tag |

## Restore the database

Two independent mechanisms:

- **Point-in-time (RDS automated backups):** any second within the retention
  window (14 days in prod). Use this for "someone deleted data at 14:02".
  ```bash
  aws rds restore-db-instance-to-point-in-time \
    --source-db-instance-identifier conduit-prod \
    --target-db-instance-identifier conduit-prod-restore-$(date +%Y%m%d%H%M) \
    --restore-time 2026-01-01T14:01:00Z \
    --db-subnet-group-name <db-subnet-group> --vpc-security-group-ids <rds-sg>
  ```
- **Daily AWS Backup recovery point:** 35 days in prod, in a KMS-encrypted
  vault, and copyable to another region. Use this for longer windows or when
  the instance is gone. Restore from AWS Backup → Vault `conduit-prod` →
  recovery point → Restore.

Restores always create a **new** instance. To cut over:

1. Scale the API to 0 to stop writes:
   `kubectl -n conduit scale deploy/conduit-api --replicas=0`. Pause Argo CD
   auto-sync for the app first.
2. Point the app at the new instance. Update `DB_HOST` in the
   `conduit/<env>/app` secret, or rename the instances so the endpoint keeps
   its name, then let ESO refresh.
3. Scale back up, verify, re-enable sync, and bring the original instance under
   Terraform (`terraform import` or a rename) before the next apply.

Practise this in dev every quarter. An untested backup is not a backup.

## Replace the EKS cluster

Kubernetes upgrades are in place: change `kubernetes_version` and apply. EKS
upgrades the control plane, then the managed node groups roll. PDBs and zone
spread keep the app available. Upgrade add-ons first if their charts require
it.

To replace a cluster (e.g. to change something that forces replacement):

1. `terraform apply -target=module.environment.module.eks` to create the new
   cluster.
2. `terraform apply` for everything else. This installs Argo CD, which
   recreates all add-ons and the app from Git. The database, cache and secrets
   live outside the cluster and are unaffected. Prometheus history is lost
   unless its EBS snapshot is restored.

## Access when things are broken

- **No kubectl access:** access is through EKS access entries. Any role in
  `cluster_admin_principal_arns` can be used, including the Terraform apply
  role.
- **Argo CD down:** the app keeps running, and only deploys stop. Use
  `kubectl -n argocd get pods` and `kubectl -n argocd logs deploy/argo-cd-argocd-repo-server`.
- **Cluster down:** logs are still in CloudWatch, and RDS and ElastiCache
  metrics and alarms are still in CloudWatch.
