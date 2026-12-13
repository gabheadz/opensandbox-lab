SHELL := /bin/sh
CONTAINER_CLI = docker
COMPOSE := $(CONTAINER_CLI) compose
PROFILE := --profile demo
SERVER_IMAGE := opensandbox/server:release-1.3.0
EXECD_IMAGE := opensandbox/execd:release-1.3.0
EGRESS_IMAGE := opensandbox/egress:release-1.3.0
K8S_SCRIPT := scripts/k8s-demo.sh

.PHONY: help prepare up build demo run verify ps logs down config clean \
	k8s-check k8s-prepare k8s-demo k8s-run k8s-verify k8s-ps k8s-logs

help:
	@echo "Targets:"
	@echo "  prepare        Pull required images and build the demo image"
	@echo "  up             Start the OpenSandbox server (health-gated)"
	@echo "  demo           Run the full scripted walkthrough"
	@echo "  run SCRIPT=... Run one script, e.g. make run SCRIPT=03_isolation.py"
	@echo "  verify         Run the demo and assert no sandboxes leak"
	@echo "  ps             Show lab + sandbox containers"
	@echo "  logs           Follow server logs"
	@echo "  down           Stop the server and demo containers"
	@echo "  config         Validate docker-compose.yaml"
	@echo "  clean          Down + remove any leftover sandbox containers"
	@echo ""
	@echo "Kubernetes mode (existing cluster; no Docker):"
	@echo "  k8s-check      Preflight checks and SDK environment bootstrap"
	@echo "  k8s-prepare    Pull sandbox images into the cluster (first run)"
	@echo "  k8s-demo       Run scripts 00 -> 05 against the cluster"
	@echo "  k8s-run SCRIPT=... Run one script, e.g. make k8s-run SCRIPT=03_isolation.py"
	@echo "  k8s-verify     Run all scripts and assert cleanup via CRs and API"
	@echo "  k8s-ps         Show BatchSandbox CRs and sandbox pods"
	@echo "  k8s-logs       Follow the OpenSandbox server logs"

prepare:
	$(CONTAINER_CLI) pull $(SERVER_IMAGE)
	$(CONTAINER_CLI) pull $(EXECD_IMAGE)
	$(CONTAINER_CLI) pull $(EGRESS_IMAGE)
	$(CONTAINER_CLI) pull alpine:3.20
	$(CONTAINER_CLI) pull python:3.12-slim
	$(CONTAINER_CLI) pull gradle:9.3.0-jdk25
	$(COMPOSE) $(PROFILE) build demo

up:
	$(COMPOSE) up -d --wait opensandbox-server

build:
	$(COMPOSE) $(PROFILE) build demo

demo: up build
	$(COMPOSE) $(PROFILE) run --rm demo sh -c 'python 00_check.py && python 01_quickstart.py && python 02_files_and_python.py && python 03_isolation.py && python 04_lifecycle_cleanup.py && python 05_java_gradle_build.py'

run: up build
	@test -n "$(SCRIPT)" || (echo "Usage: make run SCRIPT=03_isolation.py"; exit 1)
	$(COMPOSE) $(PROFILE) run --rm demo python "$(SCRIPT)"

verify: demo
	@curl -fsS http://127.0.0.1:8090/health; echo
	@if $(CONTAINER_CLI) ps --format '{{.Names}}' | awk '/^sandbox-/{found=1} END{exit !found}'; then \
		echo "ERROR: sandbox containers are still running:"; \
		$(CONTAINER_CLI) ps --format '{{.Names}}' | awk '/^sandbox-/'; \
		exit 1; \
	else \
		echo "No sandbox containers remain. OK"; \
	fi

ps:
	@$(COMPOSE) ps
	@echo "--- sandbox containers ---"
	$(CONTAINER_CLI) ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}' | awk 'NR==1 || /^sandbox-/'

logs:
	$(COMPOSE) logs -f --tail=200 opensandbox-server

down:
	$(COMPOSE) $(PROFILE) down --remove-orphans

config:
	$(COMPOSE) config --quiet

clean:
	-$(COMPOSE) $(PROFILE) down --remove-orphans
	@for c in $$(docker ps -a --format '{{.Names}}' | awk '/^sandbox-/'); do \
		echo "Removing container $$c"; \
		$(CONTAINER_CLI) rm -f "$$c"; \
	done
	@echo "Cleanup complete."

k8s-check:
	sh $(K8S_SCRIPT) --check

k8s-prepare:
	sh $(K8S_SCRIPT) --prepare

k8s-demo:
	sh $(K8S_SCRIPT) --all

k8s-run:
	@test -n "$(SCRIPT)" || (echo "Usage: make k8s-run SCRIPT=03_isolation.py"; exit 1)
	sh $(K8S_SCRIPT) "$(SCRIPT)"

k8s-verify:
	sh $(K8S_SCRIPT) --all --verify

k8s-ps:
	sh $(K8S_SCRIPT) --ps

k8s-logs:
	sh $(K8S_SCRIPT) --logs
