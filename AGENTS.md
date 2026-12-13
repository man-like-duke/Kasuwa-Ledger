# AGENTS.md

Working conventions for the Kasuwa Ledger repository. Read this before changing code.

## Product

Sales, stock and customer-debt ledger for small shops. The application is deliberately small;
the surrounding DevSecOps platform is the portfolio focus. Keep the app simple, explicit and
auditable.

## Layout

```
app/
  api/            FastAPI routers, one module per resource
  services/       Business rules + transactions (no HTTP types here)
  migrations/     Alembic environment and versions
  scripts/        Operational helper scripts (seed.py)
  static/         Plain HTML/CSS/JS UI, no build step
  config.py       pydantic-settings configuration
  db.py           Engine, session factory, get_session dependency
  logging.py      JSON log formatter
  metrics.py      Per-application Prometheus registry
  models.py       SQLAlchemy 2 declarative models
  schemas.py      Pydantic request/response models
  errors.py       Domain exceptions mapped to HTTP status codes
tests/            pytest suite (SQLite in-memory)
deploy/           compose stack, monitoring config, backup scripts and systemd units
infra/            Terraform: local-state bootstrap stack and reusable modules
docs/             Architecture notes and known limitations
```

## Commands

```
make install    # uv venv + pip install -r requirements-dev.txt
make lint       # ruff check app tests
make fmt        # ruff check --fix + ruff format
make test       # pytest
make run        # uvicorn app.main:app --reload

make up         # build image, start db + migrate + api (deploy/compose.yml)
make down       # stop and remove containers; keeps the db volume
make logs       # follow container logs
make migrate    # one-shot `alembic upgrade head` inside the compose stack
make seed       # sample data inside the compose stack

make migrate-local   # alembic upgrade head against the local venv DATABASE_URL
make seed-local      # seed the local venv database
```

## Rules

- Never run `terraform apply`/`destroy` or mutating `aws` commands. Terraform and AWS changes
  are handed to the human as exact commands.
- Never commit secrets. Runtime secrets live in SSM Parameter Store under `/kasuwa/`, created
  by hand. `.env` is local only and ignored.
- Migrations are never run from application startup. Alembic is executed explicitly.
- Money is `Numeric(12, 2)` and handled as `Decimal`. Never use floats for money.
- A sale either fully commits (stock decremented, sale + items written) or changes nothing.
- A sale with `paid_amount < total` must reference a customer. Overpaying a sale or a debt is
  rejected rather than stored as a credit.
- Timestamps are UTC. Reports are UTC days.
- Every deliberate security trade-off goes in `docs/known-limitations.md`.
- Keep the API unversioned and flat (`/products`, `/sales`, ...): the UI and tests depend on it.
- No new dependency without pinning an exact version in `requirements*.txt`.

## Style

- Python 3.12, ruff with the repository configuration, line length 100.
- Type hints on public functions. Domain exceptions from `app/errors.py`, never bare `raise`.
- Structured logging only: pass context via `logger.info("...", extra={...})`.
- Tests must not depend on PostgreSQL-specific behaviour; production runs PostgreSQL 16.
