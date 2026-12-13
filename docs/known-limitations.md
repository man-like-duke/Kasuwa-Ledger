# Known limitations and deliberate trade-offs

This file records every deliberate security or reliability trade-off. It grows with the
project; infra and CI entries are added as those layers land.

## Application

### No authentication or authorisation
The app has no login, sessions or roles. Anyone who can reach the API can read and write the
ledger. This is acceptable only because the demo is a single-shop portfolio deployment with no
real customer data, and access is limited by security-group rules to the operator's IP where
possible. A real deployment needs authentication, per-shop tenancy and an audit log.

### No CSRF protection
State-changing endpoints accept JSON without a CSRF token. With no cookies or ambient
credentials there is nothing for a browser to replay automatically; adding cookie-based auth
would require CSRF protection.

### No rate limiting
The API and `/metrics` have no request throttling. Host Nginx applies connection limits, but a
determined client can still exhaust the t3.micro. Acceptable for a demo that is destroyed most
of the time.

### Money precision
Money is `Numeric(12, 2)` with `Decimal` arithmetic. PostgreSQL is exact. The test suite runs on
SQLite, whose `NUMERIC` is stored as floating point, so tests avoid values where binary rounding
could matter. This is a test-database limitation only, never a production one.

### No idempotency keys
`POST /sales` and `POST /debts/payments` are not idempotent. A client retry after a timeout can
duplicate a sale or payment. Stock locking prevents overselling but not duplicate submission.
The UI disables its buttons in flight, which is not a substitute for server-side idempotency.

### Overpayment is rejected, not credited
A debt payment above the outstanding balance returns `422 overpayment`. This keeps balances
non-negative and avoids an untracked customer credit ledger. If credits become a real business
need, they need their own table and a settlement rule.

### Sales totals are server-side
Clients choose items, quantities and `paid_amount`; the total and unit prices are taken from the
catalogue at sale time. Historical prices are snapshotted on `sale_items` so later price changes
do not rewrite old sales.

### No soft deletes or edit history
Sales and payments are append-only, but products and customers can be deleted while unreferenced,
and product prices/stock can be edited without an audit trail. Deletion is refused when sales or
payments reference the row (`409`), preserving ledger integrity.

### Reports are UTC-only
A "day" is a UTC calendar day. Nigerian traders work in WAT (UTC+1), so late-evening sales fall
into the next UTC day. Fixing this needs an explicit shop timezone setting and consistent
conversion at the boundary.

### CSV formula injection
Exported cells beginning with `=`, `+`, `-`, `@`, tab or carriage return are prefixed with `'` so
spreadsheets do not execute them as formulas. The value stays readable but is no longer a formula.

### Metrics are unauthenticated
`/metrics` has no auth and exposes request paths, status codes and process details. It is bound to
loopback and scraped by Prometheus on the same host, never published publicly. Path labels use
route templates (not raw URLs) to avoid unbounded cardinality.

### Logs may contain business data
JSON access logs include method, route template, status, latency and a client IP. Application
logs include product/customer/sale identifiers, never request bodies, phone numbers or secrets.

### No pagination guarantees
List endpoints accept `limit`/`offset` with a hard cap of 500. There is no cursor, so deep
offsets degrade on large tables. Fine at single-shop scale.

### Demo failure switch
`BREAK_RELEASE=true` makes `/ready` return 500 while `/health` stays 200. This is a deliberately
shipped fault-injection switch used to demonstrate automatic rollback. It is never enabled in a
normal deployment and must be removed if this app ever handles real data.

## Containers

### One uvicorn worker, not two
The container is capped at 160 MB. A single FastAPI worker plus the uvicorn parent process already
uses most of that; a second worker would push the cgroup into the OOM killer. The image therefore
runs `--workers 1`. Raising the limit or moving to a larger instance is required before scaling
out. The Postgres container is similarly tuned (`shared_buffers=64MB`, `max_connections=20`) to
fit its 192 MB limit.

### Migrations are exempt from `restart: unless-stopped`
`migrate` is a one-shot service with `restart: "no"`. Docker's `unless-stopped` policy restarts a
container even when it exits 0, which would loop `alembic upgrade head` forever. Every long-lived
service (`db`, `api`) uses `unless-stopped`; the one-shot job does not.

### Database credentials live in `deploy/.env`
Compose reads Postgres credentials from a host file and derives the API `DATABASE_URL` from them.
The file is gitignored and must be mode `0600`. This is a local/evidence convenience: in the real
deployment the password comes from SSM Parameter Store and is injected as an environment variable
by the host, never written into the repository or the image. There is no Docker secret because no
Swarm/orchestrator is used.

### Base image tags are not digest-pinned yet
`app/Dockerfile` defaults to `python:3.12-slim`; the comment in the file shows how to resolve and
pin the digest. Pinning is mandatory before the image is treated as production-grade, because a
mutable tag can silently change the runtime.

### Security updates are applied to the base image at build time
The official `python:3.12-slim` image is rebuilt irregularly. On 2026-12-11 the current base
(cut 2026-11-24) still carried fixable HIGH CVEs in glibc, OpenSSL and zstd, which the Trivy
gate correctly rejected. The runtime stage therefore runs a targeted
`apt-get install --only-upgrade` for those packages. The versions are intentionally unpinned
(`# hadolint ignore=DL3008`): the security candidate *is* the fix, and pinning a Debian point
release breaks the build the moment Debian supersedes it. This adds a small layer, needs
network access at build time, and does not by itself make the image reproducible — digest-pinning
the base (and, if strict reproducibility is wanted, pinning these versions too) is required.
Remove the layer once the upstream image ships the fixes.

### The API container is hardened, the database container is not
The API runs read-only (`read_only: true`), with `cap_drop: ALL`, `no-new-privileges` and a
`/tmp` tmpfs. The official Postgres image cannot run with all capabilities dropped (its entrypoint
needs to `chown` and drop privileges), so `db` keeps the image's defaults; it is a trusted upstream
image and publishes no port.

### Monitoring has no Alertmanager and no notification path
The stack runs Prometheus, Grafana and node-exporter, but no Alertmanager: it is too heavy for a
1 GB instance. The four rules in `deploy/prometheus/alerts.yml` fire inside Prometheus and are
visible on the Prometheus `/alerts` page and the provisioned Grafana dashboard, but nothing
emails or pages anyone. Checking the UI over SSM port forwarding, or running
`deploy/scripts/alert-drill.sh`, is the only way to see an alert. Grafana's own alerting (which
could notify without Alertmanager) is not configured.

### TLS is terminated outside the compose stack
Only `127.0.0.1:8000` (API) and `127.0.0.1:3000` (Grafana) are published. TLS termination and
security headers are added with the host Nginx layer; until then both UIs are loopback-only and
the intended remote access path is SSM port forwarding. Prometheus publishes no port at all.

### Monitoring fits a 1 GB instance only at steady state
Memory limits add up to 704m: db 192m, api 160m, prometheus 160m, grafana 160m, node-exporter
32m; `migrate` is one-shot. Docker, the kernel and page cache need the rest of the 1 GB.
Prometheus keeps 3 days of data and Grafana can approach its 160m limit on first dashboard load.
This is a deliberate trade-off; a larger host or managed monitoring would be safer.

### Alerts depend on a textfile metric the application does not emit
`BackupStale` and the backup-age panel read `kasuwa_backup_last_success_timestamp_seconds`. The
backup job must write `/var/lib/node_exporter/textfile_collector/kasuwa_backup.prom` on the host
(Unix line endings, epoch seconds). If the file is missing the series does not exist,
`BackupStale` never fires and the panel is empty, so a backup job that stopped running entirely
looks healthy. `node_textfile_scrape_error` exposes a malformed file.

### node-exporter mounts the host root read-only
Reporting CPU, memory, swap and disk needs `/proc`, `/sys` and `/`. The root mount is read-only
but gives the container read access to every host file; it drops all capabilities, runs as
`nobody` and cannot write to the host. This is the standard node-exporter deployment.

### Disk and swap queries assume a Linux host
`DiskAbove80` and the disk panel select `mountpoint="/"`. On Docker Desktop the root filesystem
label differs, so the panel is empty locally; the compose stack targets Linux. An instance
without a swap file reports swap used as 0, so the swap panel stays flat.

### The backup directory is a host bind mount
`node-exporter` bind-mounts `/var/lib/node_exporter/textfile_collector` read-only. If the directory
is missing Docker creates it root-owned, which may not be writable by the backup job; a production
host should create it deliberately with permissions that let the backup job write and node-exporter
read. A malformed file (for example CRLF line endings) surfaces as
`node_textfile_scrape_error 1` rather than as a missing alert.

### Data volume is not backed up
Postgres writes to the named volume `db_data` on the instance root disk. Durability depends on the
S3 backups bucket and the snapshot timer added with the infrastructure stack; until then, losing
the instance loses the ledger. `BackupStale` only proves that the backup job wrote a timestamp; it
does not verify the contents or restorability of a backup.

## CI and supply chain

### Actions are pinned by commit SHA, not tag
Every `uses:` in `.github/workflows/ci.yml` is pinned to a full commit SHA resolved with
`git ls-remote`, with the human-readable tag in a trailing comment. Dependabot keeps the pins
current. A mutable tag can be moved by an upstream compromise; a SHA cannot.

### SAST uses a small local ruleset, not a large registry ruleset
CI runs only `.semgrep/rules.yml`, which keeps the gate deterministic and offline-friendly (no
Semgrep registry call). The trade-off is coverage: these rules target the highest-risk sinks for
this codebase (eval/exec, shell injection, SQL string interpolation, unsafe pickle/YAML,
FastAPI debug mode, and wildcard CORS with credentials) and are not a substitute for a broad
ruleset. Adding `p/python` is possible but reintroduces a network dependency and a ruleset that
changes outside the repository; if that is wanted, mirror the rules into `.semgrep/` instead.

### gitleaks is free for personal accounts only
`gitleaks/gitleaks-action` requires a `GITLEAKS_LICENSE` secret when the repository belongs to an
organization. Personal accounts do not need it. CI passes the secret through; an organization
without it will fail the `secrets` job with an explicit license error.

### Trivy scans only fixed HIGH/CRITICAL issues
`ignore-unfixed: true` means images are not blocked on vulnerabilities with no upstream fix.
Severities below HIGH are not enforced. `.trivyignore` is currently empty; any entry added must
carry a reason and review date, and ignoring a fixable issue weakens the gate. The vulnerability
database is downloaded at scan time, so scans depend on network access and a fresh DB.

### pip-audit audits direct, pinned dependencies
`pip-audit -r requirements.txt` resolves and audits the runtime requirement set. It does not
audit the dev dependencies or the base image (Trivy covers the image). A vulnerability without a
fix still fails the job; silencing it requires a documented, time-boxed ignore.

### Publishing happens on every main push
The `publish` job runs for any push to `main`, including documentation-only changes, and pushes
`ghcr.io/<owner>/<repo>:sha-<full-sha>`. Tags are immutable per commit and `:latest` is never
used, but GHCR storage grows without a retention policy; prune old SHA tags periodically. Images
get a signed provenance attestation (`id-token: write` on that job only) but are not cosign-signed
and have no SBOM attestation yet.

### `packages: write` is scoped to one job
The workflow default is `contents: read`. Only `publish` adds `packages: write` (and
`id-token: write` for provenance). PR workflows run with read-only tokens and no registry
credentials.

### Dependabot Terraform entries are added with the infra stacks
Dependabot fails a version-update job with `directory_not_found` when a configured directory does
not exist, so the `/infra/envs/prod` entry is enabled together with that stack. The
`/infra/bootstrap` entry exists now; `infra/modules/github-oidc` has no external dependencies to
track. The `docker-compose` entry tracks the hardcoded `postgres:16-alpine` image in
`deploy/compose.yml`; the API image is built from `${IMAGE_REPO}:${IMAGE_TAG}` and is not a
Dependabot-managed dependency.

### Branch protection is manual
`docs/branch-protection.md` documents the exact UI steps. Nothing in the repository enforces
protection; a repository admin can still merge without checks until the ruleset is created.

### CI job names are the branch-protection contract
Renaming a job (for example `lint-test (ruff, pytest)`) silently removes it from the required
checks, because GitHub matches on the displayed name. Update branch protection whenever a job
name changes.

## Backups

### Dumps are plain SQL and the backup unit runs as root
`deploy/scripts/backup.sh` produces gzip-compressed plain SQL. Local dumps are unencrypted on
disk (gitignored) and S3 objects use SSE-S3 (`AES256`), not SSE-KMS or client-side encryption.
The systemd unit runs as root because it drives the Docker socket, which is already
root-equivalent on the host. The restore test publishes a throwaway PostgreSQL container on a
random loopback port with a generated password and removes it when it exits.

### The restore test compares row counts, not row contents
`deploy/scripts/restore-test.sh` restores into a tmpfs-backed `postgres:16-alpine` container and
compares `count(*)` for every table in the `public` schema against the live database. A dump that
restores the expected shape but corrupts values still passes, and a live database that has already
lost rows becomes the reference. Checksums or a known-good fixture would catch more; neither is
implemented.

### Backup retention lives outside this repository
The script keeps only the latest local dump and never deletes S3 objects. Bucket versioning,
lifecycle expiry and Object Lock are configured on the bucket, not here, so an unconfigured
bucket grows without bound and has no protected history.

### `pg_dump` runs against the live database
The backup streams a consistent snapshot from the running `db` container without stopping the
API. On a 1 GB instance the extra `pg_dump` process and gzip are noticeable for a few seconds;
the daily timer runs at 02:00 UTC to keep that away from peak use. Restores are not in-place:
the tested path restores into a throwaway container, and the actual recovery procedure is still
a manual runbook step.

## Infrastructure

### Bootstrap state is local and unbacked-up
`infra/bootstrap` creates the state bucket, so it cannot use that bucket as its own backend.
Its `terraform.tfstate` lives on the operator's machine, is gitignored, and has no locking or
remote backup. Losing it while the buckets carry `prevent_destroy` makes cleanup awkward and
detaches Terraform from real resources. Keep an encrypted copy out of band and apply bootstrap
from one machine at a time.

### `ReadOnlyAccess` is account-wide
The `kasuwa-plan` role attaches the AWS managed `ReadOnlyAccess` policy. It can read nearly every
resource in the account, including resources owned by other projects, not just the state bucket.
A PR job that assumes this role therefore has broad read visibility. The alternative is a curated
read policy covering only the services this repository plans; that would need maintenance as the
stacks grow.

### The plan role can write to the state bucket
`kasuwa-plan` needs `s3:PutObject` and `s3:DeleteObject` for the S3-native lock file, so it can
also write new state versions and delete objects in the state bucket. Any same-repository branch
whose PR workflow assumes the role can therefore modify state. Protection relies on repository
write access, branch protection, and reviewing plan output before merge; the trust subject is the
exact `pull_request` string requested for this project.

### Command status reads need `Resource: "*"`
`ssm:GetCommandInvocation`, `ssm:ListCommandInvocations` and `ec2:DescribeInstances` have no IAM
resource-level permissions, so the deploy policy uses `Resource: "*"`. `GetCommandInvocation`
can read the output of commands run by any principal in the account, and command output often
contains secrets. The only real isolation is a dedicated AWS account per project. The CI policy
is the minimum that still lets a deploy wait for and read its own command.

### `ssm:SendCommand` is effectively root on tagged instances
`AWS-RunShellScript` executes arbitrary commands as root under the SSM agent. The
`ssm:resourceTag/Project = kasuwa-ledger` condition limits the blast radius to instances with that
tag, but anyone who can change EC2 tags can widen it. The deploy role is only assumable through
the `production` GitHub environment subject, which should require reviewers.

### Buckets use SSE-S3 without access logging or replication
Both buckets use SSE-S3 (`AES256`), versioning, an ownership control that disables ACLs, a
public-access block and a TLS-only bucket policy. They do not use SSE-KMS, S3 access logging or
cross-region replication: the portfolio account has no log-archive bucket and no multi-region
requirement. The backups bucket expires objects and noncurrent versions after 14 days and aborts
incomplete multipart uploads after one day. The state bucket keeps all noncurrent versions for
recovery, so its storage grows with the number of applies rather than being capped.

### The GitHub OIDC provider is shared per account
AWS allows one OIDC provider per URL per account. `create_oidc_provider = true` makes this stack
the owner; `false` reuses a provider created by another project. Creating a duplicate fails
safely with `EntityAlreadyExists`, and `prevent_destroy` stops this stack from deleting a provider
that other projects trust. Whichever project owns it can still change its client ID list or
thumbprints, which affects every project that uses it; this stack only pins the default audience
`sts.amazonaws.com`.

### Budget notifications are not a spending cap
`aws_budgets_budget` sends email at 80% actual and 100% forecast of the monthly limit. Budgets do
not stop resources or deny API calls, so a runaway instance or data transfer still incurs cost.
The emails also go to a single address with no on-call rotation.

### Checkov skips are deliberate
`infra/.checkov.yaml` skips access logging, cross-region replication, SSE-KMS and S3 event
notifications. Each skip has a reason in the file; no skip hides a fixable issue without a
documented trade-off. Checkov passes the `Resource: "*"` deploy statement because these SSM/EC2
actions are not restrictable, so they are not skipped.
