# Architecture

This document walks through Kasuwa Ledger component by component. The diagram in `README.md` is the
30-second view; this is the full picture. Deliberate trade-offs are cross-referenced to
`docs/known-limitations.md`.

## Topology

```
GitHub                          AWS (single account, single region)
 ┌────────────┐   OIDC (sts:AssumeRoleWithWebIdentity)
 │ Actions    │──────────────────────────────────────────────► IAM roles
 │ CI / Deploy│                                              kasuwa-plan  (pull_request)
 │ Infra      │                                              kasuwa-deploy(env:production)
 └─────┬──────┘
       │ push sha-<commit>
       ▼
 GHCR registry ── pull ──► EC2 t3.micro (Ubuntu 24.04)
                              ├─ Nginx :80/:443  (TLS, rate limit, headers)
                              ├─ api container    127.0.0.1:8000 (loopback)
                              ├─ db container     compose network only
                              ├─ prometheus       compose network only
                              ├─ grafana          127.0.0.1:3000 (loopback)
                              └─ node-exporter    compose network only
```

Everything billable and reachable is the single EC2 instance behind one security group (TCP 80/443
only). Administration and deploys use AWS Systems Manager, never SSH.

## Application (`app/`)

- **Framework**: FastAPI with a factory (`app/main.py:create_app`), unversioned flat routes
  (`/products`, `/sales`, `/debts/…`, `/reports/…`, `/health`, `/ready`, `/metrics`).
- **Persistence**: SQLAlchemy 2 + Alembic. Money is `Numeric(12, 2)` end-to-end as `Decimal`;
  timestamps are UTC. Migrations never run at startup — the one-shot `migrate` compose service runs
  `alembic upgrade head` before the API starts.
- **Transactions**: a sale locks the referenced products (`SELECT … FOR UPDATE`), validates stock
  and payment rules, decrements stock and writes the sale + items in one commit. Any failure raises
  before commit and leaves stock untouched. Debt payments lock the customer row and reject
  overpayment rather than storing a credit.
- **Observability**: JSON structured logging; a per-application Prometheus registry exposes
  `http_requests_total`, `http_request_duration_seconds` and `http_errors_total`. A middleware
  attaches `x-request-id` and the security/CSP headers and emits access logs.
- **UI**: plain HTML/JS served by FastAPI from `app/static` — no build step.

## Containers (`deploy/compose.yml`)

| Service | Image | `mem_limit` | Published | Notes |
|---|---|---|---|---|
| `db` | `postgres:16-alpine` | 192m | none | tuned `shared_buffers=64MB`, `max_connections=20` |
| `migrate` | `${IMAGE_REPO}:${IMAGE_TAG}` | 128m | none | one-shot `alembic upgrade head`, `restart: "no"` |
| `api` | same image | 160m | `127.0.0.1:8000` | non-root UID 10001, `read_only`, `cap_drop: ALL`, 1 worker |
| `prometheus` | `prom/prometheus:v3.17.0` | 160m | none | 3-day retention |
| `grafana` | `grafana/grafana:13.4.0` | 160m | `127.0.0.1:3000` | provisioned, anonymous access off |
| `node-exporter` | `prom/node-exporter:v1.13.1` | 32m | none | host `/proc` `/sys` `/` read-only + textfile dir |

The API image is built from `app/Dockerfile` (builder venv → non-root runtime), tagged
`sha-<full-commit>` and stored in GHCR. Only loopback ports are published; Nginx is the single
public entry point.

## Edge and TLS

- **Nginx** (host) terminates TLS 1.2/1.3, sets HSTS + security headers, denies `/metrics`, limits
  mutating requests (5 r/s with burst), and proxies to `127.0.0.1:8000`.
- **Certificates** come from Let's Encrypt via `deploy/scripts/setup-https.sh` (staging default),
  using the DuckDNS domain that the instance keeps pointed at its dynamic public IPv4.

## Monitoring and alerts

Prometheus scrapes `api:8000/metrics` and `node-exporter:9100` over the compose network and loads
four rules (`KasuwaApiDown`, `HighErrorRate`, `DiskAbove80`, `BackupStale`) from
`deploy/prometheus/alerts.yml`. There is **no Alertmanager**; alerts are viewed in the Prometheus
and Grafana UIs (Grafana over SSM port-forward). The backup job publishes its success timestamp to
node-exporter's textfile collector, which drives `BackupStale`.

## Backups

`deploy/scripts/backup.sh` (systemd timer, 02:00 UTC) dumps Postgres to gzip, uploads to the
backups bucket with SSE-S3, verifies the object size, and only then updates the success metric.
`deploy/scripts/restore-test.sh` restores the latest dump into a throwaway `postgres:16-alpine`
container (tmpfs data dir, random loopback port) and compares row counts for every table.
See `docs/backup-restore.md`.

## Infrastructure (`infra/`)

- **`bootstrap/`** (local state, applied once): the S3 **state** bucket, the S3 **backups** bucket
  (both versioned, SSE-S3, public-access blocked, deny-insecure-transport, `prevent_destroy`), the
  monthly **budget**, and the **GitHub OIDC** provider + `kasuwa-plan` / `kasuwa-deploy` roles.
- **`envs/prod/`** (S3 backend): the `network` module (VPC, one public subnet in one AZ, IGW,
  public route table, emptied default SG), the `security` module (80/443 ingress, no SSH, all
  egress) and the `compute` module (EC2 `t3.micro`, encrypted gp3 root, IMDSv2, instance role,
  cloud-init that installs Docker/CLI/Nginx/SSM agent/swap/DuckDNS timer but never starts the app).
- **CI plan** (`.github/workflows/infra.yml`): `fmt`, `validate`, Checkov and a plan-only
  `terraform plan` that posts a PR comment and skips cleanly until the state backend and role are
  configured. There is **no apply job**.

## Deployment path

1. Push to `main` → `CI` runs and `publish` pushes `ghcr.io/…/kasuwa-ledger:sha-<commit>`.
2. `Deploy` workflow assumes `kasuwa-deploy` via OIDC, discovers the instance by the
   `Project=kasuwa-ledger` tag, and sends an SSM Run Command that clones the public repo, checks
   out the exact commit and runs `deploy/scripts/deploy.sh <tag>`.
3. `deploy.sh` materialises `/opt/kasuwa/.env` from SSM, renders/installs Nginx, pulls the image,
   starts the stack, waits for the API to become healthy, and installs the backup timer.
4. The workflow smoke-tests `https://$DOMAIN`; on failure it rolls back to the previous tag and
   keeps the run red.

## Cross-cutting decisions

- **SSM instead of SSH** — no key pair, no port 22 (`docs/decisions/0001-ssm-over-ssh.md`).
- **Host Nginx instead of an in-compose proxy** (`docs/decisions/0002-host-nginx.md`).
- **Single instance, public subnet, no NAT/EIP/LB** (`docs/decisions/0003-single-instance-tradeoffs.md`).
- **Ephemeral production and gated workflows** (`docs/decisions/0004-ephemeral-prod.md`).

Every accepted security/reliability trade-off is in `docs/known-limitations.md`.
