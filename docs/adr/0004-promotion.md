# 0004. Deploy by committing image tags; promote by pull request

Status: accepted

## Decision

- Images are tagged with the full git SHA and pushed to ECR repositories with
  immutable tags.
- App CI commits the tag to `gitops/apps/conduit/values-dev.yaml` through a
  reusable workflow owned by this repo, using a GitHub App token scoped to this
  repo. Argo CD deploys it.
- App CI then verifies the deployment (version check, smoke tests, k6
  baseline comparison) against the real dev environment.
- Prod is promoted by `promote.yml`, which opens a PR copying the dev tags.
  Merging the PR is the deploy, and reverting it is the rollback.

## Alternatives considered

- **Argo CD Image Updater.** Less glue code, but promotion becomes implicit and
  the perf gate cannot sit between "built" and "deployed to prod".
- **CI runs `helm upgrade` / `kubectl`.** CI would need cluster credentials,
  and the cluster state would no longer be described by Git.

## Consequences

- Every change to what runs is a commit, so there is an audit trail and an
  easy revert.
- If both app repos merge at the same moment, both push to this repo at the
  same time. The bump workflow handles this by rebasing and retrying.
- The verify step runs after dev is already updated, so a failing perf gate
  stops promotion rather than preventing the dev deploy. That is the intent:
  dev is where the measurement happens.
