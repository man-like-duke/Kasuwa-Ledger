# Backups and restore

`deploy/scripts/backup.sh` dumps the compose database to a gzip file, and
`deploy/scripts/restore-test.sh` proves that dump can be restored by comparing every
application table against the live database.

## How it works

| Piece | Behaviour |
|---|---|
| `backup.sh` | `pg_dump` inside the `db` container, plain SQL, gzip, UTC timestamp `kasuwa-YYYYMMDDTHHMMSSZ.sql.gz` |
| `BACKUP_TARGET=s3` (default) | `aws s3 cp --sse AES256`, then `aws s3api head-object` and a content-length check |
| `BACKUP_TARGET=local` | writes to `BACKUP_DIR` (default `./backups`) and deletes every older local dump |
| Success metric | after success only, atomically renames a temp file to `kasuwa_backup.prom` in `TEXTFILE_DIR` |
| Failure | exits non-zero, keeps the previous `kasuwa_backup.prom`, and leaves any existing dump untouched |
| `restore-test.sh` | starts `postgres:16-alpine` with a tmpfs data dir and a random loopback port, restores, compares row counts, always removes the container |

The scripts read `POSTGRES_DB`, `POSTGRES_USER`, `BACKUP_BUCKET` and friends from the
environment. On the instance, systemd supplies them from `/opt/kasuwa/.env`; locally, source
`deploy/.env` first. `ENV_FILE=/path/to/.env` is also supported.

## Local test procedure (no AWS)

Prerequisites: Docker with Compose, Bash, `gzip` and `mktemp`. No AWS credentials are used.

### 1. Start the stack with sample data

```bash
cp deploy/.env.example deploy/.env    # first time only; set POSTGRES_PASSWORD
docker compose -f deploy/compose.yml build api
docker compose -f deploy/compose.yml up -d
docker compose -f deploy/compose.yml run --rm migrate python -m app.scripts.seed
```

### 2. Take a local backup

```bash
set -a
. <(sed 's/\r$//' deploy/.env)
set +a
export BACKUP_TARGET=local
export BACKUP_DIR="$PWD/backups"
export TEXTFILE_DIR="$(mktemp -d)"

bash deploy/scripts/backup.sh
ls -l "$BACKUP_DIR"
gzip -t "$BACKUP_DIR"/kasuwa-*.sql.gz
cat "$TEXTFILE_DIR/kasuwa_backup.prom"
```

`sed 's/\r$//'` makes the procedure safe when `deploy/.env` was created on Windows with CRLF
line endings; a plain `. deploy/.env` would otherwise put a carriage return in every value.

Expected: one `kasuwa-<timestamp>.sql.gz`, a valid gzip archive, and a metric whose value is the
current Unix time.

### 3. Restore and compare

```bash
BACKUP_TARGET=local BACKUP_DIR="$PWD/backups" bash deploy/scripts/restore-test.sh
```

Expected: a PASS/FAIL table for every table in the `public` schema and
`RESULT: PASS (N tables match)`.

### 4. Prove the failure path leaves the metric alone

```bash
cp "$TEXTFILE_DIR/kasuwa_backup.prom" /tmp/kasuwa-metric.before

if BACKUP_TARGET=local BACKUP_DIR="$PWD/backups" POSTGRES_DB=does_not_exist \
  bash deploy/scripts/backup.sh; then
  echo "unexpected success"; exit 1
fi

cmp /tmp/kasuwa-metric.before "$TEXTFILE_DIR/kasuwa_backup.prom" &&
  echo "metric unchanged after failed backup"
```

Expected: the backup exits non-zero and `cmp` reports no difference.

### 5. Prove only the latest dump is kept

```bash
sleep 1
bash deploy/scripts/backup.sh
ls -1 "$BACKUP_DIR"/kasuwa-*.sql.gz | wc -l   # expected: 1
```

### 6. Clean up

```bash
docker compose -f deploy/compose.yml down
rm -rf "$BACKUP_DIR"
```

`backups/` is gitignored.

## Production notes

- `BACKUP_TARGET` defaults to `s3`; set `BACKUP_BUCKET` in `/opt/kasuwa/.env`. `BACKUP_PREFIX` is
  optional.
- The upload uses SSE-S3 (`--sse AES256`). Bucket versioning, lifecycle rules and Object Lock are
  configured outside this repository.
- The timer runs at 02:00 UTC with `Persistent=true` and `RandomizedDelaySec=300`. Installation
  and restore steps live in `RUNBOOK.md`.
- The backup job needs write access to the node-exporter textfile directory. If it cannot write,
  the run exits non-zero after the dump/upload, so `BackupStale` still fires.
