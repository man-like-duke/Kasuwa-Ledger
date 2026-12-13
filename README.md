# Kasuwa Ledger

Sales, stock and customer-debt ledger for small shops — the application half of a DevSecOps
portfolio project. The app is intentionally small; the platform around it (Terraform, OIDC,
SSM-based deploys, monitoring) is the focus.

## What it does

- Catalogue products with SKU, price and stock.
- Record multi-line sales in one transaction; stock is decremented under a row lock and
  overselling is rejected.
- Track customer debt: a sale with an unpaid balance must name a customer.
- Record debt payments; overpayment is rejected rather than stored as credit.
- Daily report (revenue, cash collected, items sold, outstanding debt) and CSV export.
- Operational endpoints: `/health`, `/ready`, `/metrics`.
- Plain HTML/JS UI served from `/` — no build step.

## Quick start

```bash
uv venv --python 3.12
uv pip install -r requirements-dev.txt
# macOS/Linux: source .venv/bin/activate
# Windows:     .venv\Scripts\Activate.ps1
cp .env.example .env             # optional; defaults to SQLite in the current directory
python -m alembic upgrade head   # works on SQLite locally and PostgreSQL in production
python -m app.scripts.seed
python -m uvicorn app.main:app --reload
```

The default `DATABASE_URL` is SQLite for convenience. Production uses PostgreSQL:

```
DATABASE_URL=postgresql+psycopg://kasuwa:...@127.0.0.1:5432/kasuwa
```

Migrations are never applied at application start. Run `alembic upgrade head` explicitly (the
`migrate` compose service does this before the API starts).

## Run the container stack

```bash
cp deploy/.env.example deploy/.env    # set POSTGRES_PASSWORD and IMAGE_* placeholders
make up                               # builds the image, waits for db, migrates, starts api
make seed                             # optional sample products and customers
```

The API binds to `127.0.0.1:8000` only; nothing is published publicly. The compose build
context is the repository root, so with `-f app/Dockerfile` Docker reads the ignore rules from
`app/Dockerfile.dockerignore` (BuildKit's Dockerfile-adjacent convention), not `app/.dockerignore`.

### Verify the stack

```bash
curl -fsS http://127.0.0.1:8000/health          # {"status":"ok"}
curl -fsS http://127.0.0.1:8000/ready           # {"status":"ready","database":"ok"}

docker compose -f deploy/compose.yml ps                       # db healthy, migrate exited 0
docker compose -f deploy/compose.yml exec api id              # uid=10001(kasuwa)
docker compose -f deploy/compose.yml run --rm migrate alembic current
docker stats --no-stream                                       # memory against 160m/192m limits
```

Prove readiness tracks the database:

```bash
docker compose -f deploy/compose.yml stop db
curl -i http://127.0.0.1:8000/ready      # HTTP 503, {"database":"unreachable"}
curl -i http://127.0.0.1:8000/health     # still HTTP 200
docker compose -f deploy/compose.yml start db
sleep 5
curl -i http://127.0.0.1:8000/ready      # HTTP 200 again
```

### Monitoring

The same compose file starts a monitoring stack sized for a 1 GB instance:

| Service | `mem_limit` | Published |
|---|---|---|
| `prometheus` | 160m | no — compose network only |
| `grafana` | 160m | `127.0.0.1:3000` |
| `node-exporter` | 32m | no — compose network only |

Prometheus scrapes `api:8000/metrics` and `node-exporter:9100`, keeps 3 days of data and loads
the four rules in `deploy/prometheus/alerts.yml` (`KasuwaApiDown`, `HighErrorRate`, `DiskAbove80`,
`BackupStale`). There is no Alertmanager; alerts are visible in the Prometheus and Grafana UIs.

Grafana is provisioned from files: the `prometheus` datasource and the `Kasuwa Ledger` dashboard
(request rate, p95 latency, 5xx ratio, CPU, memory, swap used, disk used, backup age). Anonymous
access is disabled, so set `GRAFANA_ADMIN_PASSWORD` in `deploy/.env` before `make up`.

The backup job (not part of this stack) publishes its success time as a textfile metric:

```bash
sudo mkdir -p /var/lib/node_exporter/textfile_collector
now=$(date +%s)
printf '# TYPE kasuwa_backup_last_success_timestamp_seconds gauge\nkasuwa_backup_last_success_timestamp_seconds %s\n' "$now" \
  | sudo tee /var/lib/node_exporter/textfile_collector/kasuwa_backup.prom >/dev/null
```

`BackupStale` fires after 93600 s (26 h) without an update. If the file never exists the series
is absent and the alert cannot fire — see `docs/known-limitations.md`.

Validate the Prometheus config and rules with the pinned image (no server required):

```bash
docker run --rm -v "$PWD/deploy/prometheus:/etc/prometheus:ro" \
  --entrypoint promtool prom/prometheus:v3.17.0 check config /etc/prometheus/prometheus.yml
docker run --rm -v "$PWD/deploy/prometheus:/etc/prometheus:ro" \
  --entrypoint promtool prom/prometheus:v3.17.0 check rules /etc/prometheus/alerts.yml
# or simply: make check-monitoring
```

Run the alert drill — it stops `api`, waits for `KasuwaApiDown` to fire, restarts `api` and waits
for the alert to resolve:

```bash
make drill          # bash deploy/scripts/alert-drill.sh
```

The script polls Prometheus from inside the compose network because Prometheus publishes no port.

### Reach Grafana without opening a port

Grafana listens on `127.0.0.1:3000` on the instance. Forward it through SSM Session Manager:

```bash
aws ssm start-session \
  --target i-0123456789abcdef0 \
  --region eu-west-1 \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["3000"],"localPortNumber":["3000"]}'
```

Then browse `http://127.0.0.1:3000` and sign in with `GRAFANA_ADMIN_USER` /
`GRAFANA_ADMIN_PASSWORD`. Use the same pattern with port `8000` for the API. No security group
change and no public listener is needed.

### Pin the base image digest

```bash
docker buildx imagetools inspect python:3.12-slim --format '{{json .Manifest}}'
# then set the ARG in app/Dockerfile to python:3.12-slim@sha256:<digest>
```

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `DATABASE_URL` | `sqlite+pysqlite:///./kasuwa.db` | SQLAlchemy URL |
| `LOG_LEVEL` | `INFO` | JSON log verbosity |
| `ENVIRONMENT` | `development` | Free-form environment label |
| `DB_ECHO` | `false` | Echo SQL (debug only) |
| `BREAK_RELEASE` | `false` | Demo switch: `/ready` returns 500 |

Secrets are never read from this file in production. They come from SSM Parameter Store under
`/kasuwa/` and are injected into the container environment by the host deploy script.

## API

| Method | Path | Notes |
|---|---|---|
| `GET/POST` | `/products` | List (limit/offset/search) and create |
| `GET/PATCH/DELETE` | `/products/{id}` | Delete refused if sales reference it |
| `GET/POST` | `/customers` | List and create |
| `GET/PATCH/DELETE` | `/customers/{id}` | Delete refused if history exists |
| `POST` | `/sales` | Items + `paid_amount`; total computed server-side |
| `GET` | `/sales` | Recent sales, newest first |
| `POST` | `/debts/payments` | Rejects overpayment |
| `GET` | `/debts/outstanding` | Debtors with a positive balance |
| `GET` | `/customers/{id}/balance` | Unpaid, payments, balance |
| `GET` | `/reports/daily?date=YYYY-MM-DD` | Revenue, cash, items, outstanding debt |
| `GET` | `/reports/export.csv` | Full sales ledger |
| `GET` | `/health` | Liveness, no database access |
| `GET` | `/ready` | 503 if the database is unreachable, 500 if `BREAK_RELEASE` |
| `GET` | `/metrics` | Prometheus exposition |

Errors are JSON: `{"detail": "...", "code": "..."}` where `code` is a stable machine-readable
identifier such as `insufficient_stock`, `overpayment` or `conflict`.

### Report semantics

`GET /reports/daily` is scoped to one UTC day except for `outstanding_debt`:

| Field | Meaning |
|---|---|
| `revenue` | Value of sales created that day (`sum(total)`) |
| `cash_collected` | `sum(paid_amount)` of those sales plus debt payments received that day |
| `items_sold` | Sum of quantities on those sale lines |
| `outstanding_debt` | Current debt across all customers, not date-scoped |

`POST /sales` takes items and `paid_amount`; totals, line prices and line totals are computed
from the catalogue server-side, so a client cannot dictate the price it pays.

## Money rules

- `Numeric(12, 2)` / `Decimal` end to end; totals are `unit_price × quantity`.
- `paid_amount <= total` is enforced in the API and by a database check constraint.
- `paid_amount < total` requires `customer_id` — again both API and database.
- `balance = sum(total - paid_amount) - sum(debt_payments)`.
- Payments cannot exceed the balance, so balances never go negative.

## Tests and linting

```bash
make lint     # ruff check app tests
make test     # pytest (SQLite in-memory, foreign keys on)
```

Covered: stock rules (including multi-line atomicity), debt arithmetic, overpayment, readiness
and its 503/500 paths, daily report totals, CSV export and formula-injection escaping, metrics
labels, and request security headers.

## Layout

See `AGENTS.md`. Security trade-offs are documented in `docs/known-limitations.md`.
