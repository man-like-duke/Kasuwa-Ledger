# Kasuwa Ledger

Sales, stock and customer-debt ledger for small shops — the application half of a DevSecOps
portfolio project. The app is intentionally small; the platform around it (Terraform, OIDC,
SSM-based deploys, monitoring) is the focus.

## Pitch

Kasuwa Ledger is a single-shop **sales, stock and customer-debt ledger** with the discipline of a
real production system wrapped around it. A FastAPI + PostgreSQL app records multi-line sales in
one transaction — stock is decremented under a row lock, overselling is rejected, and a sale with
an unpaid balance must name a customer, whose debt can never go negative.

The point of the project is the platform, not the app. Every change flows through a gated GitHub
Actions pipeline (secrets scan, lint, unit tests, SAST, dependency audit, image scan, Terraform
`fmt`/`validate`/Checkov and a plan-only `terraform plan`), deploys to AWS **without a single
long-lived credential** (GitHub OIDC → IAM → SSM Run Command), rolls back automatically when a
release fails its smoke test, backs up the database to a versioned S3 bucket and proves those
backups restore. It costs about a cent and a half an hour while it is up, and can be torn down to
nothing but two S3 buckets.

## What it does

- Catalogue products with SKU, price and stock.
- Record multi-line sales in one transaction; stock is decremented under a row lock and
  overselling is rejected.
- Track customer debt: a sale with an unpaid balance must name a customer.
- Record debt payments; overpayment is rejected rather than stored as credit.
- Daily report (revenue, cash collected, items sold, outstanding debt) and CSV export.
- Operational endpoints: `/health`, `/ready`, `/metrics`.
- Plain HTML/JS UI served from `/` — no build step.

## Architecture

```mermaid
flowchart LR
    subgraph GH["GitHub"]
        SRC["Source + PRs"] --> CI["CI: gitleaks · ruff+pytest · semgrep · pip-audit · hadolint · trivy"]
        CI --> GHCR["GHCR image sha-<commit>"]
        CI --> DEPLOY["Deploy workflow (OIDC)"]
        INFRA["Infra workflow: fmt · validate · checkov · plan"] --> SRC
    end

    subgraph AWS["AWS account (single region)"]
        OIDC["IAM OIDC roles:<br/>kasuwa-plan / kasuwa-deploy"]
        SSM["SSM Parameter Store<br/>/kasuwa/* (SecureString)"]
        S3S[("S3 state bucket<br/>versioned")]
        S3B[("S3 backups bucket<br/>14-day lifecycle")]
        BUD["AWS Budget (alert only)"]
        VPC["VPC · public subnet · IGW"]
        SG["Security group: 80/443 only"]
        EC2["EC2 t3.micro<br/>IMDSv2 · SSM agent"]
    end

    DEPLOY -->|"SSM Run Command"| EC2
    OIDC --> DEPLOY
    OIDC --> INFRA
    EC2 --> SSM
    EC2 --> S3B
    S3S -.->|"Terraform state"| INFRA

    subgraph HOST["Instance (Ubuntu 24.04)"]
        NGINX["Nginx :80/:443 TLS + rate limit"]
        API["api container :8000 (loopback)"]
        DB[("Postgres container")]
        MON["Prometheus · Grafana · node-exporter (loopback)"]
        BKP["systemd backup timer (02:00 UTC)"]
    end

    NGINX --> API
    API --> DB
    NGINX -->|"/metrics deny all"| MON
    MON --> API
    BKP --> DB
    BKP --> S3B
    DU["DuckDNS → dynamic public IPv4"] --> NGINX

    OPS["Operator"] -->|"SSM Session Manager"| EC2
```

Everything that is reachable from the internet is **Nginx on 80/443**. The API (`127.0.0.1:8000`),
Grafana (`127.0.0.1:3000`), Prometheus and Postgres are loopback/compose-network only. See
`docs/architecture.md` for the full component-by-component walk-through.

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

## Pipeline and gates

Four workflows sit on top of a protected `main` branch (see `docs/branch-protection.md`). PRs
cannot merge until the required checks pass, and production changes only leave `main` through the
gated deploy path.

| Workflow | Trigger | What it does | Gate |
|---|---|---|---|
| `CI` (`.github/workflows/ci.yml`) | every PR + push to `main` | `secrets` (gitleaks), `lint-test` (ruff + pytest), `sast` (semgrep), `sca` (pip-audit), `dockerfile-lint` (hadolint), `build-scan` (trivy), `publish` (GHCR, `main` only) | six checks required on PR; merge blocked until green |
| `Infra` (`.github/workflows/infra.yml`) | PR touching `infra/**` | `fmt` (`terraform fmt -check`), `validate` (`init -backend=false`), `checkov`, `plan` (plan-only `terraform plan` for `infra/envs/prod`) | plan comment on PR; no apply job exists |
| `Deploy` (`.github/workflows/deploy.yml`) | CI push to `main` succeeded, or manual `workflow_dispatch` | OIDC → discover instance → SSM `deploy.sh` → smoke test → auto-rollback on failure | `DEPLOY_ENABLED == 'true'` + `production` environment reviewers |
| `Backup verify` (`.github/workflows/backup-verify.yml`) | manual `workflow_dispatch` | run `restore-test.sh` on the instance over SSM | `DEPLOY_ENABLED == 'true'` + `production` environment |

Gate properties that apply across the board:

- **Actions are pinned by commit SHA**, never by tag (Dependabot keeps the pins current).
- **Least-privilege permissions**: every workflow defaults to `contents: read`; only `publish`
  adds `packages: write` (+`id-token: write` for provenance), only `Deploy`/`Backup verify` add
  `id-token: write`, only `Infra`'s `plan` job adds `pull-requests: write`.
- **AWS access is OIDC only** — no `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` anywhere. The
  `kasuwa-deploy` role is trusted only by the `production` GitHub environment; the `kasuwa-plan`
  role only by the `pull_request` subject.
- **Nothing is applied by CI.** `terraform apply` is a local operator action; CI can only plan
  (see `docs/known-limitations.md`).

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

## Security controls

The controls are layered; the deliberate gaps are recorded in `docs/known-limitations.md`.

| Layer | Controls |
|---|---|
| Identity & access | GitHub OIDC → least-privilege IAM roles (no long-lived AWS keys); instance role is SSM-core plus `/kasuwa/*` parameter reads and backups-bucket read/write; deploy role can `ssm:SendCommand` only on instances tagged `Project=kasuwa-ledger` |
| Secrets | runtime secrets live in SSM Parameter Store `/kasuwa/` (SecureString), materialised to `/opt/kasuwa/.env` (mode `0600`) at deploy time and never printed or committed |
| Network | no SSH anywhere (Session Manager only); security group allows only TCP 80/443 ingress; IMDSv2 required on the instance |
| Edge (host Nginx) | TLS 1.2/1.3 with HSTS, `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`; `/metrics` is `deny all`; rate limit on mutating requests |
| Containers | non-root UID 10001 for the API, `read_only: true`, `cap_drop: ALL`, `no-new-privileges`, per-service `mem_limit`, loopback-only published ports (`127.0.0.1:8000`, `127.0.0.1:3000`) |
| Data | S3 buckets are private, versioned, SSE-S3, ACL-disabled, with public-access blocks and a deny-insecure-transport policy; backups expire after 14 days |
| Supply chain | gitleaks (secrets), semgrep (SAST rules), pip-audit (SCA), trivy (image HIGH/CRITICAL), hadolint (Dockerfile), Checkov (Terraform), signed provenance on the published image |

The application itself is deliberately **unauthenticated** (no login, CSRF or rate limiting in the
API) — it is a demo ledger that is destroyed between sessions. Those and every other accepted gap
are itemised in `docs/known-limitations.md`.

## Cost

Honest numbers for the production stack as configured (`t3.micro`, one 16 GiB gp3 root volume, one
public IPv4 address, `us-east-1`). Prices move; treat these as order-of-magnitude.

| Resource | ~Rate | Notes |
|---|---|---|
| EC2 `t3.micro` (Linux on-demand) | ~$0.0104/hr | ~$7.56/month if left on all month |
| Public IPv4 address | ~$0.005/hr | required (no NAT/EIP alternative); ~$3.65/month |
| Root EBS `gp3` 16 GiB | ~$1.28/month | 3000 IOPS / 125 MB/s baseline included |
| S3 (2 buckets + versioned state/backups) | <$0.05/month | backups expire after 14 days |
| Budget + IAM + OIDC + IGW/route | free | budget alerts are free |

**Steady state ≈ $0.015/hr**, so a typical 4-hour review session costs **≈ $0.06** and a full
24-hour day **≈ $0.37**. Leaving it on all month is **≈ $12.50**. The 2026-12-18 live session ran
for 2h19m21s (16:02:22Z–18:21:43Z): roughly **$0.04** of EC2 compute plus about **$0.004** of
EBS/related charges.

How cost is kept low:

- One `t3.micro`, one AZ, one public subnet, **no NAT gateway**, **no Elastic IP**, **no load
  balancer**, **no extra EBS volumes** — the only billable compute/storage is the instance, its
  root volume and its public IPv4.
- The stack is **destroyed between sessions** (see `docs/decisions/0004-ephemeral-prod.md`); the
  monthly budget alarm warns at 80% actual / 100% forecast but does **not** cap spending.
- Containers are memory-capped to fit 1 GB and logs are size-capped.

**What a bare `terraform destroy` leaves:** the bootstrap layer — the **budget**, the **GitHub
OIDC provider** and the two **IAM roles** — plus the two `prevent_destroy` S3 buckets. Terraform
refuses to delete those buckets; a full cleanup empties and deletes them separately. The roles,
OIDC provider and budget are free; keeping the two buckets costs a few cents of S3 storage. The
instance, its root volume, the public IPv4, all Docker volumes, certificates and any running
processes disappear.

**2026-12-18 cleanup outcome:** the production stack, both S3 buckets and all `/kasuwa/*` SSM
parameters were deleted. At the operator's decision the zero-cost IAM roles, OIDC provider and
monthly budget were retained. No billable Kasuwa AWS resource remains. Teardown and the
"nothing billable remains" checklist live in `TEARDOWN.md`; captures are in
`docs/evidence/12-teardown-verification.txt` and `docs/evidence/13-zero-aws-footprint.txt`.

## Break it on purpose

Four demos prove the safety machinery actually fires. Each has a clean-up step.

### 1. A leaked secret is blocked by gitleaks

```bash
git checkout -b demo/leak
echo 'AWS_SECRET_ACCESS_KEY = "AKIAIOSFODNN7EXAMPLE"' > leaked.txt   # obviously fake
git add leaked.txt && git commit -m "demo: leak a secret"
git push -u origin demo/leak
# open a PR — the `secrets (gitleaks)` check fails and merge is blocked
git checkout main && git branch -D demo/leak   # delete the branch; the secret never reaches main
```

### 2. A broken release is rolled back automatically

```bash
# On the instance (or via the deploy/.env before pushing a demo commit):
#   set BREAK_RELEASE=true  → /ready returns 500, /health stays 200
# Push to main, then:
#   Actions → Deploy → Run workflow → tag sha-<40hex>
# The smoke test fails on /ready, the Rollback job redeploys the previous tag,
# and the workflow stays red on purpose.
```

The `deploy.sh` script records `/opt/kasuwa/.previous_tag` before each deploy; `rollback.sh`
checks out that commit and redeploys it. Rollback is only safe while migrations are backward
compatible (documented in `docs/known-limitations.md`).

### 3. Alert drill (KasuwaApiDown)

```bash
make drill   # stops api, waits for KasuwaApiDown to fire, restarts api, waits for resolve
```

The script talks to Prometheus through the compose network (Prometheus publishes no port).

### 4. Restore test

```bash
# local, no AWS: prove the latest dump restores with matching row counts
# (full procedure in docs/backup-restore.md)
BACKUP_TARGET=local BACKUP_DIR="$PWD/backups" bash deploy/scripts/restore-test.sh
```

On the instance the same script runs over SSM via the manual `Backup verify` workflow.

## Reproduce it

From an empty AWS account to a live, monitored ledger:

1. **Bootstrap once** — `infra/bootstrap` (local state): state + backups buckets, budget, OIDC
   roles. Copy `terraform.tfvars.example` → `terraform.tfvars`, `terraform init && apply`.
2. **Create the SSM parameters** by hand under `/kasuwa/`: `db_password`, `secret_key`,
   `duckdns_token` (SecureStrings), plus optional `domain`, `grafana_admin_password`, etc.
3. **Apply production** — `infra/envs/prod`: fill `backend.tf` placeholders and
   `terraform.tfvars` (`backups_bucket_name`, `domain_name`), then `init && apply`.
4. **Set repository variables** (`docs/branch-protection.md`): `DEPLOY_ENABLED=false` initially,
   `AWS_DEPLOY_ROLE_ARN`, `AWS_PLAN_ROLE_ARN`, `AWS_REGION`, `DOMAIN`; create the `production`
   GitHub environment with reviewers.
5. **Deploy** — push to `main` (CI publishes `sha-<commit>` to GHCR), set `DEPLOY_ENABLED=true`,
   run the `Deploy` workflow (`workflow_dispatch` with the `sha-<40hex>` tag).
6. **Enable HTTPS** — one SSM session: `sudo bash /opt/kasuwa/repo/deploy/scripts/setup-https.sh`
   (staging first, then `CERTBOT_STAGING=false` for production).
7. **Verify** — `smoke-test.sh` (runs in the deploy workflow), `make drill`, `Backup verify`
   workflow, Grafana over SSM port-forward.
8. **Tear down** — follow `TEARDOWN.md`. Destroy production; for a full removal, empty/delete both
   bootstrap buckets and remove the `/kasuwa/*` SSM parameters. The IAM/OIDC/budget layer is free
   and can be left in place or removed with the rest.

## Live session evidence

The whole stack was built and drilled in one recorded live session on 2026-12-18: bootstrap →
production apply → first deploy → HTTPS staging → OIDC workflow deploy → auto-rollback drill →
alert drill → backup/restore test. Later that day the production stack, both S3 buckets and all
`/kasuwa/*` SSM parameters were destroyed/deleted; only the zero-cost IAM roles, GitHub OIDC
provider and monthly budget were intentionally retained, so no billable Kasuwa AWS resource
remains. The narrative and evidence index are in [`docs/SESSION-REPORT.md`](docs/SESSION-REPORT.md);
the redacted command captures are under `docs/evidence/` (kept as local operator evidence, not
committed by default). Safe, applicable screenshots are collected in
`docs/evidence/screenshots/`; one screenshot that showed a plaintext local credential was
deliberately excluded.

## Known limitations

Every deliberate security/reliability trade-off is recorded with its reasoning in
`docs/known-limitations.md`. The headline items: the API has **no authentication**, **no CSRF
protection** and **no rate limiting**; `/metrics` is unauthenticated (loopback only); there is
**one uvicorn worker** to fit the 160 MB container limit; the **base image is not digest-pinned
yet**; there is **no Alertmanager**; backups are **plain SQL over SSE-S3** and the restore test
compares **row counts, not contents**; the plan role has **account-wide `ReadOnlyAccess`** and the
state bucket is writable by it; and CI **cannot apply Terraform** (apply needs near-admin IAM and
stays a local operator action).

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
