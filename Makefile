# Platform Lab. `make help` lists targets.
SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

LAB          := $(CURDIR)/.lab
export KUBECONFIG := $(LAB)/kubeconfig
TF           := tofu -chdir=infra
TF_VARS      := -var backup_dir=$(CURDIR)/backups -var secrets_file=$(LAB)/secrets.env -var kubeconfig_path=$(KUBECONFIG)

.PHONY: help
help: ## List targets
	@grep -hE '^[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*## "}{printf "  \033[1m%-22s\033[0m %s\n",$$1,$$2}'

# ---------------------------------------------------------------- environment

.PHONY: up
up: prereqs $(LAB)/secrets.env ## Create everything (cluster, platform, staging, production) and wait until healthy
	@mkdir -p backups && chmod 0777 backups
	@scripts/lib.sh release_ready
	@start=$$(date +%s); \
	scripts/registry-cache.sh up && \
	$(TF) init -input=false >/dev/null && \
	$(TF) apply -auto-approve -input=false $(TF_VARS) && \
	LAB_START=$$start scripts/wait-healthy.sh && \
	scripts/lib.sh record "make up" $$(( $$(date +%s) - start ))

.PHONY: down
down: ## Destroy the cluster. Backups in ./backups and secrets in .lab/ are kept
	@# Everything inside the cluster dies with it: drop it from state instead of uninstalling one by one.
	@for r in $$($(TF) state list 2>/dev/null | grep -v '^module.cluster'); do $(TF) state rm "$$r" >/dev/null; done
	$(TF) destroy -auto-approve -input=false $(TF_VARS)

.PHONY: cache
cache: ## Image caches kept between rebuilds: containers and disk used
	@scripts/registry-cache.sh status

.PHONY: status
status: ## Argo CD applications, rollouts, and the URLs
	@kubectl -n argocd get applications.argoproj.io -o custom-columns='APP:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision'
	@echo; kubectl get rollouts.argoproj.io -A -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,PHASE:.status.phase,STEP:.status.currentStepIndex,STABLE:.status.stableRS'
	@echo; scripts/lib.sh urls

.PHONY: ca
ca: ## Export the lab root CA to .lab/ca.crt (for curl --cacert or your browser)
	@kubectl -n cert-manager get secret lab-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > $(LAB)/ca.crt
	@echo "wrote $(LAB)/ca.crt  ->  curl --cacert .lab/ca.crt https://orders.localhost/orders"

.PHONY: passwords
passwords: ## Print UI credentials (Grafana, Argo CD)
	@source $(LAB)/secrets.env && echo "grafana  admin / $$GRAFANA_ADMIN_PASSWORD"
	@echo "argocd   admin / $$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"

$(LAB)/secrets.env:
	@scripts/lib.sh new_secrets $@

.PHONY: prereqs
prereqs:
	@scripts/lib.sh prereqs

# ---------------------------------------------------------------- releases

.PHONY: demo
demo: ## Canary release that succeeds, then a bad release the canary aborts (pushes to main)
	@scripts/demo.sh

.PHONY: rollback-production
rollback-production: ## Revert the last production promotion commit and push
	@scripts/rollback-production.sh

.PHONY: lead-time
lead-time: ## Commit-to-production time of the version production runs now
	@scripts/lead-time.sh

# ---------------------------------------------------------------- recovery

.PHONY: backup-now
backup-now: ## Run the backup CronJob once now (ENV=production|staging)
	@scripts/backup-now.sh $(or $(ENV),production)

.PHONY: restore
restore: ## Restore the newest dump (or FILE=...) into ENV (default production)
	@scripts/restore.sh $(or $(ENV),production) $(FILE)

# ---------------------------------------------------------------- drills

.PHONY: drill-bad-release drill-node-loss drill-rebuild drill-burn-rate
drill-bad-release: ## Drill 1: ship a failing version to staging; expect automatic abort
	@scripts/demo.sh --bad-only --evidence
drill-node-loss: ## Drill 2: stop a worker during a k6 load test against production
	@scripts/drill-node-loss.sh
drill-rebuild: ## Drill 3: make down, make up, restore; measures RTO and data loss
	@scripts/drill-rebuild.sh
drill-burn-rate: ## Drill 5: cut staging off its database; expect the fast-burn page
	@scripts/drill-burn-rate.sh

.PHONY: load
load: ## k6 load against production (RATE=50 DURATION=5m)
	@scripts/k6.sh orders.js $(or $(RATE),50) $(or $(DURATION),5m) production

# ---------------------------------------------------------------- checks

.PHONY: check
check: ## Everything CI checks, locally (store integration tests run in CI against a PostgreSQL service)
	@for t in go golangci-lint helm kubeconform actionlint shellcheck; do \
	  command -v $$t >/dev/null || { echo "missing tool for make check: $$t"; exit 1; }; done
	cd service && go vet ./... && golangci-lint run ./... && go test -race ./...
	scripts/check-repo-identity.sh "$$(git remote get-url origin | sed -E 's#^.*github\.com[:/]##; s#\.git$$##')"
	scripts/validate-manifests.sh
	shellcheck -S warning scripts/*.sh
	@if command -v gitleaks >/dev/null; then gitleaks dir . --no-banner --redact; else echo "gitleaks not installed: skipped here, CI runs it"; fi
	$(TF) fmt -check -recursive && $(TF) init -backend=false -input=false >/dev/null && $(TF) validate
	actionlint
