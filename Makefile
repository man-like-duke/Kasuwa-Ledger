PYTHON ?= python
UV ?= uv
COMPOSE_FILE ?= deploy/compose.yml
COMPOSE ?= docker compose -f $(COMPOSE_FILE)

.PHONY: install lint fmt test run up down logs migrate seed migrate-local seed-local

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
	$(COMPOSE) up -d --build

down:
	$(COMPOSE) down

logs:
	$(COMPOSE) logs -f --tail=100

migrate:
	$(COMPOSE) run --rm migrate

seed:
	$(COMPOSE) run --rm migrate python -m app.scripts.seed

# ------------------------------------------------------- local venv without Docker

migrate-local:
	$(PYTHON) -m alembic upgrade head

seed-local:
	$(PYTHON) -m app.scripts.seed
