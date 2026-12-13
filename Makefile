PYTHON ?= python
UV ?= uv
COMPOSE_FILE ?= deploy/compose.yml
COMPOSE ?= docker compose -f $(COMPOSE_FILE)

.PHONY: install lint fmt test run up down logs migrate seed migrate-local seed-local \
        drill check-monitoring

PROMTOOL ?= docker run --rm -v "$(CURDIR)/deploy/prometheus:/etc/prometheus:ro" \
	--entrypoint promtool prom/prometheus:v3.17.0

install:
	$(UV) venv --python 3.12
	$(UV) pip install -r requirements-dev.txt

lint:
	$(PYTHON) -m ruff check app tests

fmt:
	$(PYTHON) -m ruff check --fix app tests
	$(PYTHON) -m ruff format app tests

test:
	$(PYTHON) -m pytest

run:
	$(PYTHON) -m uvicorn app.main:app --host 127.0.0.1 --port 8000 --reload

# ---------------------------------------------------------------- container stack

up:
	# api and migrate share one image tag; building both in parallel races on the export.
	$(COMPOSE) build api
	$(COMPOSE) up -d

down:
	$(COMPOSE) down

logs:
	$(COMPOSE) logs -f --tail=100

migrate:
	$(COMPOSE) run --rm migrate

seed:
	$(COMPOSE) run --rm migrate python -m app.scripts.seed

# Validate the Prometheus config and the four alert rules with the pinned image.
check-monitoring:
	$(PROMTOOL) check config /etc/prometheus/prometheus.yml
	$(PROMTOOL) check rules /etc/prometheus/alerts.yml

# Stop the API, wait for KasuwaApiDown to fire, restart it, wait for resolve.
drill:
	bash deploy/scripts/alert-drill.sh

# ------------------------------------------------------- local venv without Docker

migrate-local:
	$(PYTHON) -m alembic upgrade head

seed-local:
	$(PYTHON) -m app.scripts.seed
