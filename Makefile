# Operator entry points. CI runs the same Terraform commands
# (.github/workflows/terraform.yml); this file is for the one-time bootstrap,
# local plans, and day-2 access.
#
#   make bootstrap                 create the state bucket (once per account)
#   make init plan apply ENV=dev   any stack: ENV=global | dev | prod
#   make kubeconfig ENV=dev
#   make app-url ENV=dev           public URL of the app (the ALB's name without a domain)
#   make argocd ENV=dev            port-forward the Argo CD UI to :8080
#   make grafana ENV=dev           port-forward Grafana to :3000
#   make destroy ENV=dev           park dev (rebuild: make plan apply ENV=dev); see the README's teardown section
#   make destroy-bootstrap         delete the state bucket (last, and only for good)

SHELL        := /bin/bash
.SHELLFLAGS  := -euo pipefail -c
ENV          ?= dev
REGION       ?= us-east-1
PROJECT      ?= conduit

# Looked up on first use only (and then cached), so targets that do not touch
# AWS, such as fmt and validate, work without credentials.
ACCOUNT_ID    = $(eval ACCOUNT_ID := $(shell aws sts get-caller-identity --query Account --output text))$(ACCOUNT_ID)
STATE_BUCKET ?= $(PROJECT)-tfstate-$(ACCOUNT_ID)
CLUSTER       = $(PROJECT)-$(ENV)

ifeq ($(ENV),global)
STACK_DIR := terraform/global
else
STACK_DIR := terraform/envs/$(ENV)
endif

# Only the targets that read remote state get these in their environment.
init plan apply output destroy: export TF_VAR_state_bucket = $(STATE_BUCKET)
init plan apply output destroy: export TF_VAR_region       = $(REGION)

# Delete every object version and delete marker in a versioned bucket, 1000 at
# a time, so that the bucket itself can be deleted. Skips a missing bucket.
define empty_bucket
	@if aws s3api head-bucket --bucket $(1) 2>/dev/null; then \
	  echo "Emptying s3://$(1)"; \
	  while :; do \
	    batch=$$(aws s3api list-object-versions --bucket $(1) --max-keys 1000 --no-paginate --output json \
	      | jq -c '{Objects: ([.Versions[]?, .DeleteMarkers[]?] | map({Key, VersionId})), Quiet: true}'); \
	    [ "$$(jq '.Objects | length' <<<"$$batch")" -gt 0 ] || break; \
	    aws s3api delete-objects --bucket $(1) --delete "$$batch" >/dev/null; \
	  done; \
	fi
endef

.PHONY: help bootstrap init plan apply destroy destroy-bootstrap output kubeconfig app-url argocd argocd-password grafana grafana-password fmt validate

help:
	@sed -n '1,12p' Makefile

bootstrap:
	terraform -chdir=terraform/bootstrap init
	terraform -chdir=terraform/bootstrap apply -var region=$(REGION) -var project=$(PROJECT)

init:
	terraform -chdir=$(STACK_DIR) init -reconfigure \
	  -backend-config="bucket=$(STATE_BUCKET)" \
	  -backend-config="region=$(REGION)"

plan: init
	terraform -chdir=$(STACK_DIR) plan -out=tfplan

apply:
	terraform -chdir=$(STACK_DIR) apply tfplan

output:
	terraform -chdir=$(STACK_DIR) output

destroy: init
	@echo "Destroying $(STACK_DIR) in account $(ACCOUNT_ID). Ctrl-C to abort."; sleep 5
ifeq ($(ENV),global)
	# Terraform cannot delete a non-empty ECR repository or versioned bucket.
	# The images and perf results go with them; the next apply recreates the
	# repositories empty.
	for repo in $$(aws ecr describe-repositories --region $(REGION) \
	    --query "repositories[?starts_with(repositoryName, '$(PROJECT)-')].repositoryName" --output text); do \
	  aws ecr delete-repository --region $(REGION) --repository-name "$$repo" --force >/dev/null; \
	  echo "Deleted ECR repository $$repo"; \
	done
	$(call empty_bucket,$(PROJECT)-perf-results-$(ACCOUNT_ID))
	terraform -chdir=$(STACK_DIR) destroy
else
	# Remove the AWS resources that controllers created outside Terraform while
	# the cluster still runs them: the ALB and its DNS record (Ingress, via the
	# load balancer controller) and the Prometheus/Alertmanager EBS volumes
	# (StatefulSet PVCs, which survive their StatefulSet). Left in place, the
	# ALB blocks VPC deletion and the volumes are orphaned.
	# Argo CD is stopped first: with self-heal it would recreate what is
	# deleted, and deleting its Applications does not delete their resources.
	-aws eks update-kubeconfig --region $(REGION) --name $(CLUSTER) --alias $(CLUSTER) >/dev/null
	-kubectl --context $(CLUSTER) -n argocd scale statefulset,deployment \
	  -l 'app.kubernetes.io/component in (application-controller,applicationset-controller)' --replicas=0
	-kubectl --context $(CLUSTER) delete ingress --all --all-namespaces --wait=true --timeout=10m
	-kubectl --context $(CLUSTER) -n monitoring delete prometheus,alertmanager --all --wait=true --timeout=5m
	-kubectl --context $(CLUSTER) delete pvc --all --all-namespaces --wait=true --timeout=10m
	-kubectl --context $(CLUSTER) wait --for=delete pv --all --timeout=10m
	# The root Application carries Argo CD's resources finalizer, which only
	# the (now stopped) application controller removes; without this, the
	# uninstall of its Helm release waits on it until it times out. What it
	# would cascade-delete goes with the cluster.
	-kubectl --context $(CLUSTER) -n argocd patch application root --type merge -p '{"metadata":{"finalizers":null}}'
	terraform -chdir=$(STACK_DIR) destroy
	# RDS creates its exported-log groups itself; they are not in state.
	for lg in $$(aws logs describe-log-groups --region $(REGION) \
	    --log-group-name-prefix /aws/rds/instance/$(CLUSTER)/ --query 'logGroups[].logGroupName' --output text); do \
	  aws logs delete-log-group --region $(REGION) --log-group-name "$$lg"; echo "Deleted log group $$lg"; \
	done
endif

# The state bucket has prevent_destroy, so it is removed here rather than by
# Terraform. Run this last, after every other stack is destroyed: their state
# lives in this bucket.
destroy-bootstrap:
	@echo "Deleting s3://$(STATE_BUCKET) and scheduling its KMS key for deletion. Ctrl-C to abort."; sleep 10
	$(call empty_bucket,$(STATE_BUCKET))
	-aws s3api delete-bucket --region $(REGION) --bucket $(STATE_BUCKET)
	-aws kms schedule-key-deletion --region $(REGION) --key-id alias/$(PROJECT)-tfstate --pending-window-in-days 7

kubeconfig:
	aws eks update-kubeconfig --region $(REGION) --name $(CLUSTER) --alias $(CLUSTER)

app-url:
	@host=$$(kubectl --context $(CLUSTER) -n conduit get ingress conduit -o jsonpath='{.spec.rules[0].host}'); \
	alb=$$(kubectl --context $(CLUSTER) -n conduit get ingress conduit -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'); \
	if [ -n "$$host" ]; then echo "https://$$host"; elif [ -n "$$alb" ]; then echo "http://$$alb"; else echo "The load balancer is not ready yet."; fi

argocd:
	@echo "Argo CD UI: http://localhost:8080 (user: admin, password: make argocd-password ENV=$(ENV))"
	kubectl --context $(CLUSTER) -n argocd port-forward svc/argo-cd-argocd-server 8080:80

argocd-password:
	@kubectl --context $(CLUSTER) -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

grafana:
	@echo "Grafana: http://localhost:3000 (user: admin, password: make grafana-password ENV=$(ENV))"
	kubectl --context $(CLUSTER) -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80

grafana-password:
	@kubectl --context $(CLUSTER) -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo

fmt:
	terraform fmt -recursive terraform

validate:
	for d in terraform/bootstrap terraform/global terraform/envs/* terraform/stacks/* terraform/modules/*; do \
	  terraform -chdir=$$d init -backend=false -input=false >/dev/null && terraform -chdir=$$d validate; \
	done
