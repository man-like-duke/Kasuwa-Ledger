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
(cut 2026-11-24) still carried fixable HIGH CVEs in glibc, OpenSSL and zstd, and on
2026-12-18 it carried a fixable HIGH CVE in shadow (`passwd`/`login.defs`), which the Trivy
gate correctly rejected. The runtime stage therefore runs `apt-get upgrade -y` to move every
installed package to its current security candidate. Versions are intentionally unpinned:
the security candidate *is* the fix, and pinning a Debian point release breaks the build the
moment Debian supersedes it. This adds a small layer, needs network access at build time,
and does not by itself make the image reproducible — digest-pinning the base (and, if strict
reproducibility is wanted, pinning upgraded packages too) is required. Remove the layer once
the upstream image ships current security updates.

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
Every `uses:` in `.github/workflows/*.yml` is pinned to a full commit SHA resolved with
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

### Dependabot Terraform entries cover both stacks
Dependabot fails a version-update job with `directory_not_found` when a configured directory does
not exist, so the `terraform` entries were enabled together with the stacks. `/infra/bootstrap`
and `/infra/envs/prod` are tracked now; the shared modules have no external dependencies of their
own. The `docker-compose` entry tracks the hardcoded `postgres:16-alpine` image in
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

### Terraform apply stays local; CI is plan-only
`.github/workflows/infra.yml` runs `fmt`, `validate`, Checkov and a `terraform plan` for
`infra/envs/prod` on pull requests touching `infra/**`, and posts the plan to the pull request.
It has no apply job. Automating apply would require a role with near-admin IAM rights over every
resource the stacks manage (VPC, security groups, EC2, IAM instance profiles/policies, S3 and,
through bootstrap, budgets and OIDC), and would let a pull request mutate production without a
human at the keyboard. The plan role is deliberately limited to broad read-only access plus
state-bucket locking, and `terraform apply` remains a local operator action using the operator's
own credentials. The trade-off is that CI cannot detect post-merge drift or prove that an
approved plan was applied, and the plan job skips with a comment when `AWS_PLAN_ROLE_ARN`, the
required variables or the state backend are not configured yet; the independent `fmt`,
`validate` and `checkov` jobs still run and report in that case.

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

### The network has one public subnet, no NAT and no private tier
The VPC contains one public subnet in one availability zone (the zone-name filter pins
`<region>a`). An AZ outage takes the instance down, and the instance is the only production
server. There is no NAT gateway and no private subnet: Postgres, the API and monitoring all
run on the same public-subnet host, and isolation relies on the security group and Docker's
loopback port binds rather than subnet segmentation. Pinning the `a` suffix
keeps the placement deterministic; a region without an `a` zone would fail at plan time.

### The instance has a dynamic public IPv4 address and no EIP
Public ingress needs a public IP because there is no NAT, load balancer or EIP. The address is
assigned with `associate_public_ip_address = true`; stopping and starting the instance can
change it. The DuckDNS timer corrects the record at boot and within five minutes of a change,
but clients that cache or hardcode the IP will break, and the address cannot be allowlisted
statically. `CKV_AWS_88` is skipped for this requirement.

### Only ports 80 and 443 are reachable, and egress is unrestricted
Port 22 is absent and no key pair is created; administration and deploys use SSM Session
Manager and Run Command. If the SSM agent or its role is broken there is no SSH fallback;
recovery requires replacing the instance (or using out-of-band console tooling). Port 80 is
open to the world
for ACME HTTP-01 and the HTTP-to-HTTPS redirect (`CKV_AWS_260` skipped). Outbound traffic is
open to `0.0.0.0/0` so Docker Hub, GitHub, DuckDNS, AWS APIs and Ubuntu repositories are
reachable directly (`CKV_AWS_382` skipped); a compromised process can therefore make
arbitrary outbound connections.

### No VPC flow logs or EC2 detailed monitoring
VPC flow logs are not enabled (`CKV2_AWS_11` skipped): the portfolio account has no central
CloudWatch Logs archive, and flow logs would add a log group, IAM role and ingestion cost.
EC2 detailed CloudWatch monitoring is also disabled (`CKV_AWS_126` skipped); Prometheus with
node_exporter is the monitoring path. Network flows and per-instance CloudWatch metrics are
therefore not retained, so investigations rely on host metrics and application logs.

### Checkov EBS-optimized skip is an instance-type default
`t3.micro` is EBS-optimized by default at no extra charge, so the provider attribute is
omitted rather than forced. Checkov cannot infer that default and reports `CKV_AWS_135`;
the skip is valid only while `instance_type` remains an EBS-optimized-by-default type. If the
instance type is changed to one where optimization is optional, revisit this skip.

### Cloud-init replaces the instance on change
Cloud-init runs on first boot only and `user_data_replace_on_change = true`. Editing the
template or a variable that feeds it replaces the instance, including the root volume and the
public IP, rather than applying a change in place. A failed first boot is visible in
`/var/log/cloud-init-output.log` through SSM, but there is no SSH fallback if the agent is
unavailable. First boot also needs outbound internet for the Docker key/repository and the
AWS CLI installer; failures stop cloud-init loudly.

### Production is destroyed between sessions and workflows are gated
The production stack is applied for a demo/review session and destroys the instance, root
volume, database, `.env`, certificates and previous tag afterwards; only the bootstrap buckets,
budget, OIDC roles and hand-created `/kasuwa/*` parameters persist. `deploy.yml` and
`backup-verify.yml` are therefore gated on the `DEPLOY_ENABLED` repository variable, and backup
verification is manual-only with no schedule. A fresh host needs a manual `workflow_dispatch`
deploy after CI has already completed, and HTTPS requires `setup-https.sh` in an SSM session
before the runner's HTTPS smoke test can pass. See `docs/decisions/0004-ephemeral-prod.md`.

### Docker and AWS CLI v2 sit outside Ubuntu's normal update path
Docker comes from Docker's official apt repository with its own signing key and source list;
the key and packages are fetched over HTTPS from Docker on first boot and package versions are
not pinned. AWS CLI v2 is the latest official installer downloaded at first boot with no
pinned version or checksum to `/usr/local/bin/aws`, so unattended-upgrades does not update it.
Both need periodic manual review; enabling unattended-upgrades covers OS packages only and
automatic reboot is not configured, so kernel updates still require a maintenance reboot.

### Nginx and certbot are configured by the deploy scripts, not cloud-init
Nginx is stopped, disabled and its default site is removed after package installation;
certbot and `python3-certbot-nginx` are installed without any certificate or vhost request.
The first deploy (`deploy/scripts/deploy.sh`) renders `deploy/nginx/kasuwa-http.conf.template`
with `envsubst` for `$DOMAIN`, installs the rate-limit zone from
`deploy/nginx/kasuwa-limits.conf`, enables nginx and proxies HTTP to `127.0.0.1:8000`; port
443 serves nothing until the operator runs `deploy/scripts/setup-https.sh` once in an SSM
session. Cloud-init installs an inline `/usr/local/bin/kasuwa-wait-for-dns` helper and the
repository also provides `deploy/scripts/wait-for-dns.sh` (used by `setup-https.sh`); both read
the instance public IPv4 via IMDSv2 and poll `getent ahostsv4`. Cloud-init does not run either
helper, so HTTPS setup calls it before requesting a certificate or DuckDNS may still resolve
elsewhere.

### DuckDNS updates use a timer and the instance role
The DuckDNS timer runs immediately at boot and then every five minutes, so a changed public
IP can take up to five minutes to propagate. The first run can fail before SSM registration
or `/kasuwa/duckdns_token` exists; the timer retries every five minutes and failures appear
in the journal. The token is read from SSM SecureString with `--with-decryption` and passed
to curl through stdin/config rather than on the command line or disk, but a root shell on the
instance can still read it from SSM.

### Instance IAM is prefix-scoped, not secret-by-secret
The inline policy allows `ssm:GetParameter` and `ssm:GetParameters` on every parameter under
`/kasuwa/*`, including the DB password and application secret, and `kms:Decrypt` through the
SSM service on the AWS-managed `alias/aws/ssm` key. Any root shell on the host (Session
Manager is root) can read all of them. The S3 grant is list/get/put on the backups bucket
only, with no delete object permission; a compromised host can still read database dumps and
overwrite objects, with bucket versioning and 14-day retention as the recovery window.

### Swap is a file on the encrypted root volume
The 2 GiB swapfile shares the 16 GiB gp3 root volume with the OS, Docker images and the
Postgres volume. It is encrypted at rest with the root volume and persists via fstab, but EBS
swap is slow and heavy memory pressure can still trigger the OOM killer. There is no separate
swap volume or hibernation.

### Checkov skips are deliberate
`infra/.checkov.yaml` skips S3 access logging, cross-region replication, SSE-KMS, S3 event
notifications, VPC flow logs, EC2 detailed monitoring, the EBS-optimized check, the public IP
requirement, open port 80 ingress, open egress, and `CKV2_AWS_5`. Every skip has a reason in
the file and a matching trade-off above; `CKV2_AWS_5` is a Checkov false positive caused by
the security group being passed through module outputs into the compute module rather than
referenced in the same file. Checkov passes the `Resource: "*"` deploy statement because
these SSM/EC2 actions are not restrictable, so they are not skipped.

## Deployment

### Let's Encrypt duplicate-certificate limit makes staging the default
Let's Encrypt production limits issuance to 5 duplicate certificates per week for the same
exact set of hostnames. Re-running a certificate request during development, debugging an
SSM session or repeating a failed recording can exhaust that quota and block production TLS
for days. `deploy/scripts/setup-https.sh` therefore defaults `CERTBOT_STAGING=true`, which
adds `--staging` and uses the staging CA with much higher limits; clients must pass
`CURL_INSECURE=true` to `smoke-test.sh` for a staging certificate. Only the operator's final
recording run sets `CERTBOT_STAGING=false`. The script is idempotent: if a production
certificate already exists it skips issuance instead of burning duplicate-certificate quota,
keeps a production certificate when rerun with the staging default, and only replaces an
existing staging certificate with a production one when explicitly run with
`CERTBOT_STAGING=false`. Renewal is checked with `certbot renew --dry-run`.

### Rollback is only safe when migrations are backward compatible
`deploy/scripts/rollback.sh` checks out the previous commit and redeploys the previous image
tag; it does not restore a database backup or run a down migration. Alembic migrations run
forward in `deploy/compose.yml` before the API starts, so a rollback is only safe when the new
release's migrations are backward compatible with the old application code (for example,
additive columns or tables that the old code ignores). Destructive or rewritten migrations
require restoring the matching backup instead; see `docs/backup-restore.md`.
