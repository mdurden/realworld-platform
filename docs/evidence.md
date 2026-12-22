# Evidence: the dev environment running

Screenshots of the dev environment built from this repository in the AWS
account provided for the exercise (us-east-1), captured on 2026-12-21. Each one
names the requirement it covers. What has *not* been verified (prod, HTTPS,
the domain path) is listed in [known gaps](known-gaps.md).

The environment was parked after the capture to stop its cost, so the
addresses shown no longer answer. It can be rebuilt from this repository in
about 30 minutes (README, *Rebuild after parking*); the ALB then gets a new
name.

## Delivery

### API pipeline: test, build, deploy, verify

![API pipeline run: lint and tests, build/scan/publish, GitOps deploy, verify dev, all green](evidence/01-ci-api-run.png)

One push to `conduit-api` `main` runs the whole path with no manual step: lint,
unit and integration tests; image build, Trivy scan and push to ECR; a commit of
the new image tag to this repository (GitHub App token); and verification
against dev once Argo CD has rolled it out. *Requirement: fully automated
CI/CD, Docker on EKS.*

### Performance regression gate

![Job summary: performance check against the median of the last 4 passing runs, all endpoints ok](evidence/02-ci-perf-summary.png)

After the smoke tests, k6 loads dev and `perf/compare.js` compares each
endpoint's p95 with the median of the last passing runs (here 4), after
subtracting a control endpoint's p95 so the runner's network distance cancels
out. The method came from two false alarms on real runs; see the README's
delivery section. *Requirement: performance regression detection (bonus).*

### Terraform: apply dev, prod behind an approval

![Terraform run: static checks and apply global + dev succeeded; apply prod waiting for review](evidence/03-ci-terraform-run.png)

A push that changes Terraform applies `global` and `dev` automatically, then
stops at `apply prod` until a reviewer approves the `prod` GitHub environment.
Prod was not approved (see known gaps); the run was cancelled after this
capture. *Requirement: infrastructure as code with Terraform.*

## GitOps

### Every Argo CD application synced and healthy

![Argo CD: nine applications, all Healthy and Synced](evidence/04-argocd-apps.png)

The `root` application (app of apps) creates the add-ons (load balancer
controller, cluster autoscaler, External Secrets, Fluent Bit,
kube-prometheus-stack, metrics-server), the cluster configuration and the
`conduit` application. Charts and versions are pinned in Git.

### The application tree

![Argo CD conduit application tree: dashboard ConfigMap, services, service accounts, deployment, replica sets and pods](evidence/05-argocd-conduit-tree.png)

Everything for the app comes from `charts/conduit`: Deployments, Services,
service accounts, the dashboard ConfigMap, and one ReplicaSet per deployed
image (rev 1 to 6 for the API). The commit author's name was redacted from
the header.

### Deploy history

![Argo CD history: each deployment is a deploy(dev) commit by the CI bot, applied by the automated sync policy](evidence/06-argocd-history.png)

Each deployment is a Git revision: a `deploy(dev): api <sha>` commit made by
CI, applied by Argo CD's automated sync in about 20 seconds. The UI's Rollback
is disabled on purpose (automated sync with self-heal); a rollback is
`git revert` of the deploy commit.

## Observability

### Application metrics during a load test

![Grafana Conduit API dashboard: requests per second, error ratio, latency percentiles, in-flight requests, event loop lag, replicas, CPU and memory](evidence/07-grafana-red.png)

The Conduit API dashboard (shipped as code with the chart) during a k6 run:
rate, errors and duration by route, then saturation. The API scaled from 2 to
4 replicas under load, its dev maximum (horizontal pod autoscaler). The 5xx error ratio is
empty because there were no server errors in the window; the panel now shows
a flat 0 in that case. *Requirement: Prometheus and Grafana.*

### Database and cache, from CloudWatch

![Grafana CloudWatch panels: RDS CPU, connections, read/write latency, cache hits and misses, cache engine CPU](evidence/08-grafana-cloudwatch.png)

The same dashboard reads RDS and ElastiCache metrics from CloudWatch through
EKS Pod Identity, with no AWS keys in Grafana. The spikes line up with the
load-test runs. *Requirement: AWS managed services (RDS, ElastiCache,
CloudWatch).*

### Centralized logs

![CloudWatch Logs Insights query over the container log group: request count, average and p95 latency per API route](evidence/09-cloudwatch-logs.png)

Fluent Bit ships every container's stdout to the CloudWatch log group
`/eks/conduit-dev/containers`. The API writes one JSON line per request, so
Logs Insights can aggregate on its fields; this query gives request count and
latency per route for the last 3 hours. It was run from the AWS CLI, because
the console user lacks `logs:DescribeLogGroups`. *Requirement: centralized
logging.*

## The application

![The Conduit site showing an article with headings, a table, lists and a code block](evidence/10-app.png)

The React frontend and the API, served through the AWS load balancer at
`http://k8s-conduitdev-80b462966d-1681727050.us-east-1.elb.amazonaws.com`
(no domain, so HTTP; see known gaps). The article is a test post that
exercises the Markdown rendering.

![The same article with the browser address bar showing the load balancer URL and "Not secure"](evidence/10b-app.png)

The same page with the address bar: the load balancer's own DNS name, and the
browser's "Not secure" label for plain HTTP.
