# Grid control centre infra lab. `make help` lists targets.
SHELL := /bin/bash
.DEFAULT_GOAL := help
export PATH := $(HOME)/.local/bin:$(PATH)

help: ## list targets
	@grep -hE '^[a-zA-Z0-9_-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

## --- lifecycle --------------------------------------------------------------
tools: ## M0: install CLIs into ~/.local/bin (no sudo)
	scripts/install-tools.sh

cluster: ## M0: local registry + kind cluster (1 control plane, 2 workers)
	scripts/cluster-up.sh

up: tools cluster ## everything: cluster + platform + grid system (GitOps path)
	scripts/up.sh

down: ## remove EVERYTHING the lab created (cluster, registry, volumes, images, KVM container)
	scripts/down.sh

clean: down ## `down` + delete the offline bundle and the lab's Trivy DB (.cache/trivy)
	rm -rf bundle .cache/trivy

stop: ## stop the lab containers (frees RAM, keeps disk state); `make start` to resume
	docker stop ccl-control-plane ccl-worker ccl-worker2 ccl-registry ccl-kvm 2>/dev/null || true

start: ## resume a stopped lab
	docker start ccl-registry ccl-control-plane ccl-worker ccl-worker2 >/dev/null && kubectl wait --for=condition=Ready node --all --timeout=180s

status: ## what is running, per zone
	scripts/status.sh

## --- M1 grid system ----------------------------------------------------------
install-manual: ## M1: the "manual runbook" install (baseline for M3 measurements)
	scripts/install-manual.sh

ui: ## Kubernetes web UI (Headlamp) on http://127.0.0.1:28466/
	scripts/ui.sh

hmi: ## print the HMI URL
	@echo "HMI: http://127.0.0.1:28080/"

fault: ## M1: inject a line fault in the field simulator (LINE=9 -> Line 3-8)
	kubectl -n ccl-field exec deploy/gridsim -- python -m ccl.ctl fault $${LINE:-9}

repair: ## M1: the crew repaired the line (fault indicators reset)
	kubectl -n ccl-field exec deploy/gridsim -- python -m ccl.ctl repair

reset-grid: ## M1: back to the normal switching state
	kubectl -n ccl-field exec deploy/gridsim -- python -m ccl.ctl reset

baddata: ## M1: bias one measurement (IOA=209 -> L3-8.P, FACTOR=2.0) to see the state estimator flag it
	kubectl -n ccl-field exec deploy/gridsim -- python -m ccl.ctl baddata $${IOA:-209} $${FACTOR:-2.0}

failover: ## M1: freeze the MAIN site node, measure the backup takeover
	scripts/failover-test.sh

failback: ## M1: unfreeze MAIN and hand leadership back to it
	scripts/failback.sh

.PHONY: help tools cluster up down stop start status ui install-manual hmi fault repair reset-grid baddata failover failback

## --- M6 zones -------------------------------------------------------------------
test-zones: ## M6: prove allowed conduits work and forbidden flows are blocked
	scripts/test-zones.sh

## --- M4 hardening ---------------------------------------------------------------
harden: ## M4: CIS remediation on the kind nodes (also run by `make up`)
	scripts/harden-platform.sh

kube-bench: ## M4: CIS Kubernetes Benchmark scan (LABEL=check)
	scripts/kube-bench.sh $${LABEL:-check}

## --- M5 certificates ------------------------------------------------------------
cert-report: ## M5: certificate inventory + expiry check
	scripts/cert-report.sh

cert-rotate: ## M5: force-renew all control-zone certificates and show old/new serials
	scripts/cert-rotate-test.sh

## --- M2 KVM -> KubeVirt ---------------------------------------------------------
kvm-up: ## M2: start the legacy KVM host container (libvirt + QEMU/KVM + sshd)
	scripts/kvm-up.sh

kvm-provision: ## M2: provision legacy-app-01 on KVM with Ansible
	scripts/kvm-provision.sh

kubevirt: ## M2: install KubeVirt + CDI (images from the site registry)
	scripts/kubevirt-up.sh

migrate-vm: ## M2: cold-migrate legacy-app-01 from KVM into KubeVirt (timed)
	scripts/migrate-vm.sh

## --- M7 patch & upgrade ---------------------------------------------------------
upgrade: ## M7: GitOps upgrade to TAG under a 0.25 s HMI probe (TAG=v7 LABEL=run)
	scripts/upgrade-measure.sh $${TAG:-v7} $${LABEL:-run}

scan: ## M7: offline Trivy scan of the image running at the site
	scripts/trivy-scan.sh $$(kubectl -n ccl-control get deploy scada-fe-main -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's#ccl-registry:5000#localhost:5001#') running

patch: ## M7: CVE -> patched pipeline (FROM=v6 TAG=v7)
	FROM=$${FROM:-v6} TAG=$${TAG:-v7} scripts/patch-cve.sh
