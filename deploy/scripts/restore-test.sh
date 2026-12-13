#!/usr/bin/env bash
# Restore the latest backup into a throwaway PostgreSQL container and compare the
# row count of every application table with the live database.
#
# The throwaway container uses postgres:16-alpine with a tmpfs data directory and a
# random loopback port, so it never touches the live volume and cannot collide with
# an existing service. It is always removed, including on failure.
#
# Exit codes: 0 all tables match, 1 mismatch, restore failure, or no usable dump.
#
# Environment:
#   POSTGRES_DB, POSTGRES_USER   live database to compare against
#   BACKUP_TARGET               s3 (default) or local
#   BACKUP_BUCKET               required for s3
#   BACKUP_PREFIX               optional key prefix for s3
#   BACKUP_DIR                  local dump directory (default: <repo>/backups)
#   COMPOSE_FILE                default: <repo>/deploy/compose.yml
#   COMPOSE_DB_SERVICE          default: db
#   RESTORE_IMAGE               default: postgres:16-alpine
#   ENV_FILE                    optional file to source before reading the above
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

COMPOSE_FILE="${COMPOSE_FILE:-${REPO_ROOT}/deploy/compose.yml}"
COMPOSE=(docker compose -f "${COMPOSE_FILE}")
COMPOSE_DB_SERVICE="${COMPOSE_DB_SERVICE:-db}"

BACKUP_TARGET="${BACKUP_TARGET:-s3}"
BACKUP_DIR="${BACKUP_DIR:-${REPO_ROOT}/backups}"
BACKUP_BUCKET="${BACKUP_BUCKET:-}"
BACKUP_PREFIX="${BACKUP_PREFIX:-}"
RESTORE_IMAGE="${RESTORE_IMAGE:-postgres:16-alpine}"

RESTORE_USER="restore"
RESTORE_DB="restore"
RESTORE_PASSWORD="restore-test-$$"

log() { printf '%s [restore-test] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

if [[ -n "${ENV_FILE:-}" ]]; then
  [[ -f "${ENV_FILE}" ]] || die "ENV_FILE does not exist: ${ENV_FILE}"
  # shellcheck disable=SC1090
  set -a
  # CRLF-tolerant source: a Windows-created .env must not corrupt values.
  # shellcheck disable=SC1090
  . <(sed 's/\r$//' "${ENV_FILE}")
  set +a
fi

require_var() {
  local name="$1"
  [[ -n "${!name:-}" ]] || die "${name} is required"
}
require_var POSTGRES_DB
require_var POSTGRES_USER

case "${BACKUP_TARGET}" in
  s3)
    [[ -n "${BACKUP_BUCKET}" ]] || die "BACKUP_BUCKET is required when BACKUP_TARGET=s3"
    ;;
  local) ;;
  *) die "BACKUP_TARGET must be 's3' or 'local' (got '${BACKUP_TARGET}')" ;;
esac

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kasuwa-restore-test.XXXXXX")"
DUMP="${TMP_DIR}/dump.sql.gz"
CONTAINER="kasuwa-restore-test-$$"
STARTED=0

cleanup() {
  if [[ "${STARTED}" -eq 1 ]]; then
    docker rm -f "${CONTAINER}" >/dev/null 2>&1 || true
  fi
  rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

live_psql() {
  "${COMPOSE[@]}" exec -T "${COMPOSE_DB_SERVICE}" \
    psql -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" -v ON_ERROR_STOP=1 -At -F '|' "$@"
}

restored_psql() {
  docker exec "${CONTAINER}" \
    psql -U "${RESTORE_USER}" -d "${RESTORE_DB}" -v ON_ERROR_STOP=1 -At -F '|' "$@"
}

# ---------------------------------------------------------------- obtain latest dump
if [[ "${BACKUP_TARGET}" == "local" ]]; then
  [[ -d "${BACKUP_DIR}" ]] || die "local backup directory does not exist: ${BACKUP_DIR}"
  LATEST="$(find "${BACKUP_DIR}" -maxdepth 1 -type f -name 'kasuwa-*.sql.gz' \
    -printf '%T@ %p\n' 2>/dev/null | sort -nr | head -n 1 | cut -d' ' -f2- || true)"
  [[ -n "${LATEST}" ]] || die "no kasuwa-*.sql.gz dumps in ${BACKUP_DIR}"
  log "latest local dump: ${LATEST}"
  cp "${LATEST}" "${DUMP}" || die "cannot copy ${LATEST}"
else
  command -v aws >/dev/null 2>&1 || die "aws CLI is required for BACKUP_TARGET=s3"
  PREFIX="${BACKUP_PREFIX%/}"
  if [[ -n "${PREFIX}" ]]; then
    KEYS="$(aws s3api list-objects-v2 --bucket "${BACKUP_BUCKET}" --prefix "${PREFIX}/" \
      --query 'Contents[].Key' --output text 2>/dev/null || true)"
  else
    KEYS="$(aws s3api list-objects-v2 --bucket "${BACKUP_BUCKET}" \
      --query 'Contents[].Key' --output text 2>/dev/null || true)"
  fi
  LATEST="$(printf '%s\n' "${KEYS}" | tr '\t' '\n' |
    grep -E '/?kasuwa-[0-9]{8}T[0-9]{6}Z\.sql\.gz$' | sort | tail -n 1 || true)"
  [[ -n "${LATEST}" ]] || die "no kasuwa-*.sql.gz objects in s3://${BACKUP_BUCKET}/${PREFIX}"
  log "latest S3 object: s3://${BACKUP_BUCKET}/${LATEST}"
  aws s3 cp "s3://${BACKUP_BUCKET}/${LATEST}" "${DUMP}" --only-show-errors ||
    die "aws s3 cp failed for s3://${BACKUP_BUCKET}/${LATEST}"
fi

[[ -s "${DUMP}" ]] || die "dump is empty: ${DUMP}"
gzip -t "${DUMP}" || die "dump is not valid gzip: ${DUMP}"

# ------------------------------------------------------------ throwaway PostgreSQL
log "starting throwaway ${RESTORE_IMAGE} with a tmpfs data dir on a random port"
docker run -d --name "${CONTAINER}" \
  --label kasuwa.restore-test=true \
  --tmpfs /var/lib/postgresql/data:rw,size=256m \
  -e POSTGRES_USER="${RESTORE_USER}" \
  -e POSTGRES_PASSWORD="${RESTORE_PASSWORD}" \
  -e POSTGRES_DB="${RESTORE_DB}" \
  --publish 127.0.0.1::5432 \
  "${RESTORE_IMAGE}" >/dev/null
STARTED=1

READY=0
for _ in $(seq 1 60); do
  if docker exec "${CONTAINER}" pg_isready -U "${RESTORE_USER}" -d "${RESTORE_DB}" >/dev/null 2>&1; then
    READY=1
    break
  fi
  sleep 1
done
if [[ "${READY}" -ne 1 ]]; then
  docker logs --tail 30 "${CONTAINER}" >&2 || true
  die "throwaway PostgreSQL did not become ready"
fi

PUBLISHED="$(docker port "${CONTAINER}" 5432/tcp | head -n 1 || true)"
log "throwaway PostgreSQL ready (${PUBLISHED:-random port})"

log "restoring $(basename "${DUMP}")"
if ! gzip -dc "${DUMP}" |
  docker exec -i "${CONTAINER}" psql -U "${RESTORE_USER}" -d "${RESTORE_DB}" \
    -v ON_ERROR_STOP=1 --quiet >/dev/null; then
  die "restore failed"
fi

# ------------------------------------------------------------------ compare tables
mapfile -t LIVE_TABLES < <(live_psql -c \
  "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename")
mapfile -t RESTORED_TABLES < <(restored_psql -c \
  "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename")

[[ "${#LIVE_TABLES[@]}" -gt 0 ]] || die "no tables found in the live database"

declare -A LIVE_SET=()
declare -A RESTORED_SET=()
for table in "${LIVE_TABLES[@]}"; do
  [[ "${table}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || die "unsupported table name: ${table}"
  LIVE_SET["${table}"]=1
done
for table in "${RESTORED_TABLES[@]}"; do
  RESTORED_SET["${table}"]=1
done

FAILED=0
printf '\n%-30s %12s %12s  %s\n' "TABLE" "LIVE" "RESTORED" "RESULT"
printf '%-30s %12s %12s  %s\n' "------------------------------" "------------" "------------" "------"

for table in "${LIVE_TABLES[@]}"; do
  LIVE_COUNT="$(live_psql -c "SELECT count(*) FROM \"${table}\"")"
  if [[ -n "${RESTORED_SET[${table}]:-}" ]]; then
    RESTORED_COUNT="$(restored_psql -c "SELECT count(*) FROM \"${table}\"")"
    if [[ "${LIVE_COUNT}" == "${RESTORED_COUNT}" ]]; then
      RESULT="PASS"
    else
      RESULT="FAIL"
      FAILED=1
    fi
  else
    RESTORED_COUNT="missing"
    RESULT="FAIL"
    FAILED=1
  fi
  printf '%-30s %12s %12s  %s\n' "${table}" "${LIVE_COUNT}" "${RESTORED_COUNT}" "${RESULT}"
done

for table in "${RESTORED_TABLES[@]}"; do
  if [[ -z "${LIVE_SET[${table}]:-}" ]]; then
    printf '%-30s %12s %12s  %s\n' "${table}" "missing" "present" "FAIL"
    FAILED=1
  fi
done

if [[ "${FAILED}" -ne 0 ]]; then
  printf '\nRESULT: FAIL\n'
  exit 1
fi

printf '\nRESULT: PASS (%d tables match)\n' "${#LIVE_TABLES[@]}"
