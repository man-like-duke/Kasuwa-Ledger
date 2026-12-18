# Kasuwa Ledger runbook

Operational procedures for the single-instance deployment. Everything here runs from an operator
machine with the AWS CLI, the Session Manager plugin and access to the account; on the instance,
commands run as root in an SSM session (`aws ssm start-session --target <instance-id>`).

Symbols: `SSM#` = inside an SSM session on the instance, `LOCAL$` = on your machine, `GH` = GitHub
Actions UI.

---

## 1. Deploy

Prerequisites: production stack applied (`infra/envs/prod`), repository variables set
(`DEPLOY_ENABLED=true`, `AWS_DEPLOY_ROLE_ARN`, `AWS_REGION`, `DOMAIN`, `CURL_INSECURE`), and a
`production` GitHub environment with required reviewers.

Normal deploys are triggered by a push to `main` (CI publishes `sha-<commit>` to GHCR, then the
`Deploy` workflow runs). After recreating an ephemeral host, deploy manually:

1. `GH` → **Actions** → **Deploy** → **Run workflow**, enter the tag `sha-<40 lowercase hex>`.
2. Watch the run: **Resolve release commit** → **Locate production instance** → **Deploy over SSM**
   → **Smoke test deployed service**.
3. On failure the **Roll back over SSM** step runs automatically; the run stays red by design.

What the SSM step does (in order): clone the public repo to `/opt/kasuwa/repo`, `git fetch --depth 1`
and `git checkout --detach <sha>`, then `bash deploy/scripts/deploy.sh <tag>` which records the
previous tag, writes `/opt/kasuwa/.env` from SSM, installs Nginx, pulls and starts the stack, waits
for the API to be healthy, and installs the backup timer.

## 2. Rollback

Automatic on a failed deploy (see above). Manual rollback:

```bash
SSM# cd /opt/kasuwa/repo
SSM# bash deploy/scripts/rollback.sh
```

`rollback.sh` reads `/opt/kasuwa/.previous_tag`, checks out the commit embedded in that tag, and
runs `deploy.sh` for it without overwriting `.previous_tag`. It refuses when no previous tag
exists. Rollback only restores the previous **code and image**, not the database — it is only safe
when the new release's migrations are backward compatible (`docs/known-limitations.md`).

## 3. First-time HTTPS setup

Run once per fresh host, after the first deploy:

```bash
SSM# sudo bash /opt/kasuwa/repo/deploy/scripts/setup-https.sh
```

It waits for DNS (`wait-for-dns.sh`), installs the HTTP template, obtains a Let's Encrypt
certificate via `certbot certonly --webroot` (staging by default), installs the HTTPS template,
reloads nginx, and runs `certbot renew --dry-run`.

For the real certificate:

```bash
SSM# sudo CERTBOT_STAGING=false bash /opt/kasuwa/repo/deploy/scripts/setup-https.sh
```

The script keeps an existing production certificate when rerun with staging, and replaces a staging
certificate with a production one only when explicitly run with `CERTBOT_STAGING=false`.

## 4. Restore from backup (step by step)

Backups are daily gzip plain-SQL dumps in `s3://<backups-bucket>/kasuwa-YYYYMMDDTHHMMSSZ.sql.gz`
(SSE-S3, 14-day lifecycle, versioned).

### 4.1 Verify the latest backup restores (safe, non-destructive)

```bash
SSM# cd /opt/kasuwa/repo
SSM# ENV_FILE=/opt/kasuwa/.env KASUWA_ENV_FILE=/opt/kasuwa/.env bash deploy/scripts/restore-test.sh
```

This restores into a throwaway container and compares row counts. It is also runnable from GitHub
via the **Backup verify** workflow (manual, `DEPLOY_ENABLED=true`). Expected:
`RESULT: PASS (N tables match)`.

### 4.2 Actually restore the live database

Only when you need to roll the data back (for example after a bad release). This is destructive:

1. Stop the API so nothing writes during restore:
   ```bash
   SSM# cd /opt/kasuwa/repo
   SSM# KASUWA_ENV_FILE=/opt/kasuwa/.env docker compose --project-directory deploy --env-file /opt/kasuwa/.env -f deploy/compose.yml stop api
   ```
2. Download the latest dump to the host:
   ```bash
   SSM# aws s3 cp "s3://<backups-bucket>/$(aws s3 ls s3://<backups-bucket>/ | grep 'kasuwa-.*\.sql\.gz$' | sort | tail -n 1 | awk '{print $4}')" /tmp/restore.sql.gz
   ```
3. Restore into the `db` container:
   ```bash
   SSM# gzip -dc /tmp/restore.sql.gz | KASUWA_ENV_FILE=/opt/kasuwa/.env docker compose --project-directory deploy --env-file /opt/kasuwa/.env -f deploy/compose.yml exec -T db \
         psql -U kasuwa -d kasuwa -v ON_ERROR_STOP=1
   ```
4. Start the API and verify:
   ```bash
   SSM# KASUWA_ENV_FILE=/opt/kasuwa/.env docker compose --project-directory deploy --env-file /opt/kasuwa/.env -f deploy/compose.yml up -d api
   SSM# curl -fsS http://127.0.0.1:8000/ready
   ```

The exact compose flags above mirror what `deploy/scripts/deploy.sh` passes; in practice prefer to
re-deploy with `bash deploy/scripts/deploy.sh <tag>` after a restore so Nginx/systemd are
consistent too.

## 5. Rotate secrets

Secrets are SSM SecureStrings under `/kasuwa/`. The application reads them at deploy time
(`fetch-secrets.sh`), so rotation is: update the parameter, then re-deploy.

1. Update the parameter:
   ```bash
   LOCAL$ aws ssm put-parameter --name /kasuwa/db_password --type SecureString \
            --value "$(openssl rand -base64 32)" --overwrite
   ```
2. Re-deploy so `/opt/kasuwa/.env` is regenerated and the containers restart with the new value:
   - `GH` → **Deploy** → run with the current `sha-<commit>` tag, or
   - `SSM# bash /opt/kasuwa/repo/deploy/scripts/deploy.sh <tag>`.

`db_password`, `secret_key`, `duckdns_token` and `grafana_admin_password` are the secret
parameters; `db_user`, `db_name`, `domain`, `backup_bucket`, `image_repo` are non-secret. After
rotating `db_password` Postgres keeps serving existing connections until the container restarts, so
the re-deploy step is what actually applies it.

## 6. Certificate renewal failure

Renewal is not automated here (certbot's systemd timer is not installed by the scripts); the
operator runs it, or re-runs `setup-https.sh`, before expiry.

If `certbot renew --dry-run` or a manual renew fails:

1. Check the challenge port is reachable:
   ```bash
   SSM# systemctl status nginx && curl -sS http://<domain>/.well-known/acme-challenge/ -o /dev/null -w '%{http_code}\n'
   ```
2. Check DNS points at the instance (dynamic IP may have changed):
   ```bash
   SSM# bash /opt/kasuwa/repo/deploy/scripts/wait-for-dns.sh <domain>
   ```
3. Retry with staging to avoid burning production quota:
   ```bash
   SSM# sudo CERTBOT_STAGING=true bash /opt/kasuwa/repo/deploy/scripts/setup-https.sh
   ```
4. Inspect certbot logs: `SSM# journalctl -u certbot -n 100` (or
   `/var/log/letsencrypt/letsencrypt.log`).

**Duplicate-certificate limit**: Let's Encrypt allows only ~5 duplicate production certificates per
week for the same hostname set. Keep `CERTBOT_STAGING=true` for experiments.

## 7. Alert response

Alerts are visible in Prometheus (`/alerts`) and Grafana, reached over SSM port-forward (no
Alertmanager/paging). The four rules live in `deploy/prometheus/alerts.yml`.

| Alert | Severity | Meaning | First response |
|---|---|---|---|
| `KasuwaApiDown` | critical | `up{job="api"} == 0` for 1m | check the container: `docker compose -f deploy/compose.yml ps`, `logs api`; restart or re-deploy |
| `HighErrorRate` | warning | >5% 5xx over 5m | correlate with `logs api` and `GET /ready`; a `BREAK_RELEASE=true` flag produces 500s on `/ready` |
| `DiskAbove80` | warning | root fs >80% for 10m | `df -h /`, prune Docker (`docker system prune`), check log caps |
| `BackupStale` | critical | no successful backup >26h | run `systemctl status kasuwa-backup.service`, `journalctl -u kasuwa-backup`, then a manual `backup.sh` |

Drill the whole path with `make drill` (or `bash deploy/scripts/alert-drill.sh`).

## 8. Reaching Grafana via SSM port-forward

Grafana listens on `127.0.0.1:3000` on the instance and publishes no public port.

```bash
LOCAL$ aws ssm start-session \
         --target i-0123456789abcdef0 \
         --region us-east-1 \
         --document-name AWS-StartPortForwardingSession \
         --parameters '{"portNumber":["3000"],"localPortNumber":["3000"]}'
```

Then browse `http://127.0.0.1:3000` and sign in with `GRAFANA_ADMIN_USER` /
`GRAFANA_ADMIN_PASSWORD` (from `/opt/kasuwa/.env`). Use port `8000` the same way to reach the API
directly.

## 9. Teardown

Follow `TEARDOWN.md`: destroy the production stack (never bootstrap) and verify no billable resource
remains beyond the two S3 buckets.

## 10. Local verification without AWS

- Backups/restore: `docs/backup-restore.md`.
- Prometheus config/rules: `make check-monitoring`.
- Alert drill: `make drill`.

## 11. Troubleshooting

### `Could not assume role with OIDC: Not authorized to perform sts:AssumeRoleWithWebIdentity`

The workflow reached STS but the trust policy conditions did not match the token's claims. Check
the two conditions in order:

1. **Subject format.** `gh api repos/<owner>/<repo>/actions/oidc/customization/sub` reports
   `use_immutable_subject`. When it is `true`, GitHub issues
   `repo:<owner>@<owner-id>/<repo>@<repo-id>:...` (for example
   `repo:man-like-duke@196172008/Kasuwa-Ledger@1494823767:pull_request`), not the classic
   `repo:<owner>/<repo>:...`. Set `github_owner_id` and `github_repository_id` in
   `infra/bootstrap/terraform.tfvars` and re-apply the trust policy; the IDs are the `owner.id`
   and `id` fields of `gh api repos/<owner>/<repo>`.
2. **Environment subject.** `kasuwa-deploy` trusts only `environment:production`, which GitHub
   only puts in the token for jobs that declare `environment: production`. A job without the
   environment gets `...:ref:refs/heads/main` and is denied.
3. **Role ARN variable.** `AWS_PLAN_ROLE_ARN` / `AWS_DEPLOY_ROLE_ARN` must name an existing role in
   the same account that owns the OIDC provider.

CloudTrail (`eventName=AssumeRoleWithWebIdentity`) confirms the rejection time; it does not log
the token claims. A `terraform plan` in `infra/bootstrap` should report no changes after any manual
trust-policy fix.
