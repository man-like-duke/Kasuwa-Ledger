# 0001: Deploy over SSM instead of SSH

## Status

Accepted.

## Context

The production instance has no key pair and its security group allows only TCP 80
and 443 from the internet. Port 22 is deliberately absent, so there is no SSH path
for administration or deploying a release. The instance trusts GitHub Actions
through the `kasuwa-deploy` OIDC role, which can send SSM Run Command documents to
instances tagged `Project = kasuwa-ledger`.

The instance role can read `/kasuwa/*` parameters (with decryption through the
AWS-managed SSM key) and read/write objects in the backups bucket. It has no
long-lived AWS keys and no SSH key.

## Decision

All administration and deployment goes through AWS Systems Manager:

- Interactive troubleshooting uses Session Manager (`aws ssm start-session`).
- A release is deployed with SSM Run Command (`AWS-RunShellScript`) sent to the
  instance selected by the `Project = kasuwa-ledger` tag.
- The public repository is cloned to `/opt/kasuwa/repo` on the instance. It is
  public, so no GitHub token or deploy key is stored on the host. The deploy
  workflow fetches the exact commit from the image tag, checks it out detached,
  and runs the host script from that checkout:

  ```bash
  # Run by the SSM command written in deploy.yml (conceptual sequence)
  cd /opt/kasuwa/repo
  git fetch --depth 1 origin "$SHA"
  git checkout --detach "$SHA"
  sudo bash deploy/scripts/deploy.sh "sha-$SHA"
  ```

  The script derives the repository root from its own path, so the compose file,
  Nginx templates and systemd units used for a deploy are always the ones at
  that commit. The deploy script never clones or changes git state itself;
  rollback does the commit checkout before invoking it.

- `deploy/scripts/deploy.sh <sha-<40 hex>>` runs as root and:
  1. Validates the tag against `^sha-[0-9a-f]{40}$`.
  2. If an `api` container is running, records its current image tag in
     `/opt/kasuwa/.previous_tag` (first deploys leave no previous tag).
  3. Runs `deploy/scripts/fetch-secrets.sh`, which reads all `/kasuwa/*` SSM
     parameters with `--with-decryption`, writes `/opt/kasuwa/.env` atomically
     with mode `600`, and records `IMAGE_REPO`, `IMAGE_TAG`, `DOMAIN` and
     `BACKUP_BUCKET` from passed values, SSM, the existing file or discovery.
     Secret values are never printed.
  4. Renders the HTTPS Nginx template if `/etc/letsencrypt/live/$DOMAIN/` has a
     certificate, otherwise the HTTP template, using `envsubst '${DOMAIN}'`
     so Nginx variables are preserved. It installs the site and the
     `/etc/nginx/conf.d/kasuwa-limits.conf` rate-limit zone, tests with
     `nginx -t`, and enables/reloads nginx.
  5. Runs `docker compose pull` and `docker compose up -d` against that
     checkout's `deploy/compose.yml` with the generated `/opt/kasuwa/.env`.
     Compose starts the `db` health check, the one-shot `migrate` service and
     then the `api` service.
  6. Waits until the `api` container reports healthy, failing non-zero if it
     exits or times out.
  7. Installs `deploy/systemd/kasuwa-backup.service` and
     `kasuwa-backup.timer` from the same release checkout into
     `/etc/systemd/system/`, reloads systemd and enables the timer.

- `deploy/scripts/rollback.sh` reads `/opt/kasuwa/.previous_tag`, fetches and
  checks out the commit embedded in that tag (`sha-<40 hex>`) so compose, Nginx
  and systemd files match the old release, and runs `deploy.sh` with the
  previous tag while setting `KASUWA_SKIP_PREVIOUS_TAG=1` so `.previous_tag` is
  not overwritten. It refuses when no previous tag exists.

- First-time TLS uses `deploy/scripts/setup-https.sh` in an SSM session, not in
  the deploy workflow. It calls `wait-for-dns.sh`, installs the HTTP template,
  runs `certbot certonly --webroot -w /var/www/certbot -d "$DOMAIN"` with
  `--staging` by default (`CERTBOT_STAGING=true`), installs the HTTPS template,
  tests/reloads nginx and runs `certbot renew --dry-run`. The final production
  run sets `CERTBOT_STAGING=false`.

The backup systemd unit runs `/opt/kasuwa/repo/deploy/scripts/backup.sh` with
`/opt/kasuwa/.env` as both its `EnvironmentFile` and `KASUWA_ENV_FILE` for
compose.

## Consequences

- No inbound SSH port or SSH key exists, and the public attack surface is only
  Nginx on 80/443.
- If the SSM agent or instance role breaks there is no SSH fallback; recovery
  is through replacing the instance or out-of-band console tooling.
- Anyone who can call `ssm:SendCommand` on a tagged instance effectively has
  root on it. The deploy role is scoped to the `kasuwa-ledger` tag and gated by
  the `production` GitHub environment, but the control is IAM and review, not
  host login.
- The repository must remain public (or the SSM command must gain a credential
  mechanism) for the clone in the SSM command to work without a stored token.
- Because rollback checks out old code but does not restore the database,
  migrations must be backward compatible for a rollback to be safe. See
  `docs/known-limitations.md`.
- Let's Encrypt staging is the default for every manual HTTPS setup run so
  certificate experiments do not consume the production duplicate-certificate
  quota. See `docs/known-limitations.md`.

## Alternatives considered

- **SSH with a key pair**: requires opening port 22 or a bastion/SSM tunnel to
  22, and adds a long-lived key to manage. Rejected because Session Manager
  already gives shell access and Run Command gives auditable deploys.
- **Build the image on the instance**: conflates CI and production, needs source
  and build tools on the host and slows deploys. Rejected; the instance pulls
  the immutable `sha-*` image from GHCR.
- **Store `.env` in the repository or bake it into the image**: leaks secrets
  into git/registry history. Rejected; the host materialises it from SSM at
  deploy time with mode `600`.
