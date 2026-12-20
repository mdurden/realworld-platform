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
#   make destroy ENV=dev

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

.PHONY: help bootstrap init plan apply destroy output kubeconfig app-url argocd argocd-password grafana grafana-password fmt validate

help:
	@sed -n '1,11p' Makefile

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
	# Delete controller-created AWS resources first: the ALB and its DNS record
	# (conduit Ingress) and the Prometheus/Alertmanager EBS volumes. They are
	# not in Terraform state and would block VPC deletion or be orphaned.
	-kubectl --context $(CLUSTER) -n argocd delete applicationset conduit addon-kube-prometheus-stack --wait=true --timeout=10m
	-kubectl --context $(CLUSTER) -n argocd wait --for=delete application/conduit application/kube-prometheus-stack --timeout=10m
	terraform -chdir=$(STACK_DIR) destroy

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
	@kubectl --context $(CLUSTER) -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo

fmt:
	terraform fmt -recursive terraform

validate:
	for d in terraform/bootstrap terraform/global terraform/envs/* terraform/stacks/* terraform/modules/*; do \
	  terraform -chdir=$$d init -backend=false -input=false >/dev/null && terraform -chdir=$$d validate; \
	done
