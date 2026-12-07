SHELL := /bin/sh
COMPOSE := docker compose
PROFILE := --profile demo
SERVER_IMAGE := opensandbox/server:release-1.3.0
EXECD_IMAGE := opensandbox/execd:release-1.3.0
EGRESS_IMAGE := opensandbox/egress:release-1.3.0

.PHONY: help prepare up build demo run verify ps logs down config clean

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

prepare:
	docker pull $(SERVER_IMAGE)
	docker pull $(EXECD_IMAGE)
	docker pull $(EGRESS_IMAGE)
	docker pull alpine:3.20
	docker pull python:3.12-slim
	docker pull gradle:9.3.0-jdk25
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
	@if docker ps --format '{{.Names}}' | awk '/^sandbox-/{found=1} END{exit !found}'; then \
		echo "ERROR: sandbox containers are still running:"; \
		docker ps --format '{{.Names}}' | awk '/^sandbox-/'; \
		exit 1; \
	else \
		echo "No sandbox containers remain. OK"; \
	fi

ps:
	@$(COMPOSE) ps
	@echo "--- sandbox containers ---"
	@docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}' | awk 'NR==1 || /^sandbox-/'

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
		docker rm -f "$$c"; \
	done
	@echo "Cleanup complete."
