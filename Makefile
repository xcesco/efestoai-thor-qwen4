# efestoai-thor-qwen4 — operational Makefile
# Run `make help` for the list of targets.

SHELL := /bin/bash
.DEFAULT_GOAL := help

# Service port: single source of truth is the local .env (PICO_PORT). Since the
# 2026-12-21 switchover Pico replaced the vLLM qwen4 service on port 8000.
# Empty result (no .env) degrades gracefully to the project defaults below,
# which match the compose :- default (8000 since T02); CLI/env override still
# wins (PORT=… make up).
PORT ?= $(shell sed -n 's/^PICO_PORT=//p' .env 2>/dev/null | head -1)
PORT := $(if $(strip $(PORT)),$(strip $(PORT)),8000)
# Host bind address for the client-facing URL: same source of truth as the
# compose `ports:` mapping (PICO_BIND in .env). Fallback 127.0.0.1 =
# localhost-only (AGENTS.md rule 2); 0.0.0.0 authorized 2026-12-20.
HOST ?= $(shell sed -n 's/^PICO_BIND=//p' .env 2>/dev/null | head -1)
HOST := $(if $(strip $(HOST)),$(strip $(HOST)),127.0.0.1)
# Compose profile selection: standard | uncensored | production (Phase 7A).
# The three profiles are mutually exclusive (same port + container name).
# DEFAULT since T02 (2026-12-23): production — the validated U-fp8 reference
# preset (fp8 dense/KV, 8 slots x 262144 ctx, uncensored LoRA, vision on;
# docs/config-production-20261221.md). Override per invocation:
#   make up PROFILE=standard
PROFILE ?= production
RUN_ID ?= $(shell date +%Y%m%d-%H%M%S)
RESULTS := benchmarks/results/$(RUN_ID)

.PHONY: help doctor build test-engine models test-model up down migrate logs \
        test-api test-security test-agentic test-multimodal test-stability benchmark benchmark-full benchmark-status report dashboard validate update update-dry \
        mutex-status mutex-install mutex-uninstall vllm-restore \
        test-github-workflow t08-phase1 t08-slots test-ci verify-pins t09

help: ## Show this help
	@grep -E '^[a-zA-Z0-9_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

doctor: ## Inventory platform and check prerequisites (read-only)
	@./scripts/doctor.sh

build: ## Build Docker images (pins verified first; OCI metadata from the checkout) (T11)
	@./scripts/verify-pins.sh
	@PICO_SHA=$$(git -C upstream/pico-thor-qwen4 rev-parse HEAD 2>/dev/null || echo unknown); \
	BUILD_SHA=$$(git rev-parse HEAD 2>/dev/null || echo unknown); \
	export PICO_SHA BUILD_SHA; \
	docker compose --profile production build

test-engine: ## Run engine self-tests without model (kernel/loader/antiloop/spec-tree)
	@./scripts/test-engine.sh

models: ## Download HF checkpoints (pinned revisions; NVFP4 base + drafters + LoRA; idempotent)
	@./scripts/download-models.sh download

models-check: ## Verify local models against pinned revisions and sha256 (no download)
	@./scripts/download-models.sh check

models-list: ## Show installed model inventory and revision pins
	@./scripts/download-models.sh list

test-model: ## Validate inference with the real model (requires dedicated memory window, see R-03)
	@./scripts/test-model.sh

up: ## Start the inference service (PROFILE=standard|uncensored|production; default production) on $(HOST):$(PORT)
	@./scripts/gpu-mutex.sh ensure-pico-exclusive
	@# Container name: efestoai-thor-qwen4 (T06 migration 2026-12-23: the
	@# legacy pico-qwen4 container is gone — the legacy fallback is retired).
	@cur=$$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.service" }}' efestoai-thor-qwen4 2>/dev/null || true); \
	if [ -n "$$cur" ] && [ "$$cur" != "pico-$(PROFILE)" ]; then \
		echo "Profile switch: stopping service '$$cur' (profiles are mutually exclusive)"; \
		docker compose --profile standard --profile uncensored --profile production down; \
	fi; \
	PICO_PORT=$(PORT) PICO_HOST=$(HOST) docker compose --profile $(PROFILE) up -d
	@echo "Service [$(PROFILE)]: http://$(HOST):$(PORT)/  (dashboard + API)"

down: ## Stop the inference service (any profile)
	@docker compose --profile standard --profile uncensored --profile production down

migrate: ## T06 runtime migration: legacy project pico-qwen4 -> efestoai-thor-qwen4 (detached; watchdog + trap auto-restore; RUN_REPO/HEALTH_TIMEOUT/DRY_RUN env)
	@./scripts/migrate-container.sh

mutex-status: ## Show GPU mutex state (pico vs qwen4 + watcher container)
	@./scripts/gpu-mutex.sh status

mutex-install: ## Install persistent watcher: while qwen4 is up, pico yields (viceversa)
	@docker compose -f docker-compose.mutex.yml up -d

mutex-uninstall: ## Remove the persistent watcher container (pico-mutex)
	@docker compose -f docker-compose.mutex.yml down

vllm-restore: ## Viceversa: stop pico (if running) and bring vLLM qwen4 back up
	@./scripts/gpu-mutex.sh restore-qwen4

logs: ## Follow service logs
	@docker compose logs -f --tail=100

test-api: ## Run API tests (OpenAI/Anthropic/streaming/tools/structured)
	@./scripts/test-api.sh $(PORT)

test-security: ## Run security validation (auth matrix, admin endpoints, secrets, defaults) (T07)
	@./scripts/test-security.sh $(PORT)

test-agentic: ## Run agentic multi-turn tests
	@./scripts/test-agentic.sh $(PORT)

test-multimodal: ## Run multimodal vision tests (generated test images)
	@./scripts/test-multimodal.sh $(PORT)

test-stability: ## Run stability/soak tests (long-run, latency drift, memory)
	@./scripts/test-stability.sh $(PORT)

benchmark: ## Launch benchmark campaign in background (detached, resumable)
	@mkdir -p $(RESULTS)
	@./scripts/run-benchmark.sh $(RESULTS) $(RUN_ID) &
	@echo "Benchmark started in background. Results: $(RESULTS)"
	@echo "Check status with: make benchmark-status"

benchmark-full: ## Launch full benchmark campaign (contexts 8K..256K, concurrency 1..4)
	@mkdir -p $(RESULTS)
	@BENCH_FULL=1 ./scripts/run-benchmark.sh $(RESULTS) $(RUN_ID) &
	@echo "Full benchmark started in background. Results: $(RESULTS)"

benchmark-status: ## Show status of running/last benchmark campaign
	@./scripts/benchmark-status.sh

t08-phase1: ## T08 phase 1 — 8-slot context ladder + multimodal + prefix-cache probes (T08, issue #9)
	@./scripts/t08-phase1.sh $(abspath $(RESULTS))-8slot

t08-slots: ## T08 phase 2 — slot cycle: one detached restart per configuration (SLOTS=1|2|4|8, T08)
	@./scripts/t08-slot-cycle.sh $(SLOTS) $(abspath $(RESULTS))-$(SLOTS)slot

t09: ## T09 — benchmark + agentic regression campaign on the live 8-slot service (T09, issue #10)
	@./scripts/t09-campaign.sh $(abspath $(RESULTS))

report: ## Generate HTML report from latest benchmark results
	@./scripts/make-report.sh $(RESULTS)

dashboard: ## Generate the project consolidation dashboard (docs/dashboard.html)
	@python3 -I scripts/make-dashboard.py

validate: ## Full validation campaign (engine + model + api + agentic)
	@./scripts/validate.sh $(PORT)

update: ## Transactional upstream update: verified checkout + candidate build + gate + promote/rollback (T05; REF=..., UPDATE_* knobs in scripts/update.sh)
	@./scripts/update.sh $(REF)

update-dry: ## Preview the transactional update plan (no changes; REF=... optional)
	@UPDATE_DRY_RUN=1 ./scripts/update.sh $(REF)

test-github-workflow: ## Run the GitHub Agentic Workflow protocol tests (mock gh, isolated state)
	@./tests/github-workflow/run-tests.sh

test-ci: ## Static CI without GPU/service: pins + shellcheck + bash -n + compose config + ghw tests (T11)
	@./scripts/test-ci.sh

verify-pins: ## Verify the build pins (gitlink/upstream ref, PICO_REF, base-image digests) (T11)
	@./scripts/verify-pins.sh