# 0007. Three repositories: two app forks and a platform repo

Status: accepted

## Context

The brief says to "fork the repository to use it as the base for your
system" and to submit "your forked repository, IaC source, an architecture
diagram, and a README". It does not prescribe a layout. Its wording (singular
"repository", IaC listed separately) allows either one repository or a fork
plus a separate infrastructure repository.

RealWorld implementations are either a backend or a frontend. A full-stack
system therefore needs two of them, and both upstream repositories have their
own history, toolchain and tests.

The options considered:

1. **One repository.** Fork the API, import the frontend with `git subtree`
   (keeping its history), and add `terraform/`, `gitops/`, `charts/` and
   `docs/`.
2. **Three repositories.** Fork each app unchanged in structure, and put
   everything about running them in a separate `realworld-platform`
   repository.

## Decision

Option 2. The layout is:

| Repository | Owns | Who writes to it |
|---|---|---|
| `conduit-api` | API code, Dockerfile, tests, load test, app CI | Developers |
| `conduit-web` | Frontend code, Dockerfile, nginx config, app CI | Developers |
| `realworld-platform` | Terraform, Argo CD config, Helm chart, platform CI, docs | Platform engineers, plus the GitOps bot for image tags only |

## Reasons

- **The deployment config is separate from the code.** This is Argo CD's own
  recommendation. A tag bump does not retrigger app CI. The config history
  reads as a deploy log: every commit to `gitops/apps/` is a deployment, and
  reverting it is a rollback. Nobody needs app-repo access to change
  infrastructure, and nobody needs platform-repo access to ship app code.
- **Least privilege for CI.** App pipelines can push images to their own ECR
  repository (OIDC role trusted only for their `main` branch). Through a
  GitHub App installed only on `realworld-platform`, they can commit to it.
  Its reusable workflow refuses anything except an image tag in the dev values
  file. App CI never holds Terraform or cluster credentials.
- **Independent pipelines and release cadence.** The API (TypeScript, Prisma,
  Nx) and the frontend (react-scripts) share no tooling. In one repository,
  every workflow would need path filters, and a change to one component would
  still queue the other's checks unless those filters stay correct.
- **Upstream stays mergeable.** The forks keep the upstream layout, so
  upstream fixes can be pulled with a normal merge.

## Consequences

- Reviewers have to look at three repositories. To compensate,
  `realworld-platform` is the documented entry point, and each fork's README
  starts with a pointer to it and a list of what the fork adds.
- There is more setup: a GitHub App, a cross-repository reusable workflow,
  and variables in three repositories (README, step 4). The reusable workflow
  takes the App client ID as an input and the private key as a named secret,
  not `secrets: inherit`. The interface is therefore visible in the caller,
  and it works whether or not the repositories share an organization.
- A change that touches both the app and its deployment, such as a new
  environment variable, takes two pull requests. The app change must be
  backward compatible, or the chart change must land first. This is the usual
  discipline for independent deploys anyway.
- If `realworld-platform` is private, its Actions settings must allow access
  from the two app repositories, or the reusable workflow cannot be called.

## When to revisit

With one team owning both apps and the platform, and no need for separate
permissions, a single repository is simpler and would be my choice. The split
pays off once app teams and the platform team are different people.
