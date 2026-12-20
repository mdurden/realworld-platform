# 0005. Metrics in Prometheus/Grafana, logs in CloudWatch

Status: accepted

## Decision

- **Metrics:** kube-prometheus-stack in each cluster, with 15-day retention
  (30 days in prod) on encrypted gp3. The API exposes RED metrics with
  `prom-client`: a request duration histogram labelled by route template, plus
  in-flight requests and Node.js runtime metrics. A ServiceMonitor,
  PrometheusRules and the Grafana dashboard ship *with the app chart*, so they
  are versioned with the code they describe.
- **AWS-side metrics** (RDS, ElastiCache, ALB) stay in CloudWatch. Grafana
  reads them through a CloudWatch data source, so one dashboard shows app and
  database together. CloudWatch alarms cover the managed services directly, so
  they keep working when the cluster is down.
- **Logs:** Fluent Bit sends container and node logs to CloudWatch Logs. The
  API writes one JSON line per request, which can be queried with Logs
  Insights. Control plane, VPC flow, RDS and ALB logs go to CloudWatch or S3.
- **Alerting:** Alertmanager and CloudWatch alarms both publish to one SNS
  topic (email; extend with chat or a pager).

## Why not Amazon Managed Prometheus / Grafana

They remove the in-cluster stateful components and are the better choice at
scale or for multiple clusters. Here the self-hosted stack keeps the solution
reproducible in a fresh account without IAM Identity Center (which AMG
requires), and avoids per-metric ingestion cost while load testing. Migrating
later means adding a `remoteWrite` to AMP; the dashboards are unchanged.

## Consequences

- Prometheus data is lost if both the pod and its EBS volume are lost. EBS
  snapshots run daily, which is acceptable for operational metrics.
- Logs live in CloudWatch, outside the cluster, so they are still available
  when debugging a dead cluster.
