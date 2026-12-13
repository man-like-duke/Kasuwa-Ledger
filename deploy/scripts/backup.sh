#!/usr/bin/env bash
# PostgreSQL backup for the Kasuwa Ledger compose stack.
#
# Targets:
#   BACKUP_TARGET=s3    upload to s3://$BACKUP_BUCKET/<utc>.sql.gz with SSE AES256
#                       and verify the object with s3api head-object (production default)
#   BACKUP_TARGET=local write to $BACKUP_DIR and keep only the latest dump (no AWS needed)
#
# The success metric is written only after the dump (and the upload, for s3) succeeds.
# It is written to a temp file in the textfile directory and renamed into place, so
# node-exporter never reads a partial file. A failed run leaves the previous metric intact.
#
# Environment (on the instance these come from /opt/kasuwa/.env via systemd):
#   POSTGRES_DB, POSTGRES_USER   database to dump
#   BACKUP_TARGET               s3 (default) or local
#   BACKUP_BUCKET               required for s3
#   BACKUP_PREFIX               optional key prefix for s3
#   BACKUP_DIR                  local output directory (default: <repo>/backups)
#   TEXTFILE_DIR                node-exporter textfile directory
#                               (default: /var/lib/node_exporter/textfile_collector)
#   COMPOSE_FILE                default: <repo>/deploy/compose.yml
#   COMPOSE_DB_SERVICE          default: db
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
TEXTFILE_DIR="${TEXTFILE_DIR:-/var/lib/node_exporter/textfile_collector}"

umask 077

log() { printf '%s [backup] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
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

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kasuwa-backup.XXXXXX")"
STAGING="${TMP_DIR}/dump.sql.gz"
cleanup() { rm -rf "${TMP_DIR}"; }
trap cleanup EXIT

TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
FILENAME="kasuwa-${TIMESTAMP}.sql.gz"

log "dumping ${POSTGRES_DB} from compose service ${COMPOSE_DB_SERVICE}"
if ! "${COMPOSE[@]}" exec -T "${COMPOSE_DB_SERVICE}" \
  pg_dump -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" \
  --no-owner --no-privileges --format=plain |
  gzip -9 >"${STAGING}"; then
  die "pg_dump/gzip failed; no backup was kept and the success metric was not updated"
fi

[[ -s "${STAGING}" ]] || die "dump is empty; success metric was not updated"
gzip -t "${STAGING}" || die "dump is not valid gzip; success metric was not updated"

if [[ "${BACKUP_TARGET}" == "local" ]]; then
  mkdir -p "${BACKUP_DIR}" || die "cannot create ${BACKUP_DIR}"
  FINAL="${BACKUP_DIR}/${FILENAME}"
  mv -f "${STAGING}" "${FINAL}" || die "cannot move dump into ${BACKUP_DIR}"
  chmod 0600 "${FINAL}"

  # Requirement: keep only the latest local dump. Pruning is best effort: a prune
  # failure must not hide a backup that already succeeded.
  find "${BACKUP_DIR}" -maxdepth 1 -type f -name 'kasuwa-*.sql.gz' ! -name "${FILENAME}" \
    -delete 2>/dev/null || log "WARNING: could not remove older dumps in ${BACKUP_DIR}"

  LOCATION="${FINAL}"
else
  command -v aws >/dev/null 2>&1 || die "aws CLI is required for BACKUP_TARGET=s3"

  KEY="${BACKUP_PREFIX:+${BACKUP_PREFIX%/}/}${FILENAME}"
  URI="s3://${BACKUP_BUCKET}/${KEY}"

  log "uploading ${URI} with SSE AES256"
  aws s3 cp "${STAGING}" "${URI}" --sse AES256 --only-show-errors ||
    die "aws s3 cp failed; success metric was not updated"

  REMOTE_SIZE="$(aws s3api head-object --bucket "${BACKUP_BUCKET}" --key "${KEY}" \
    --query ContentLength --output text)" ||
    die "aws s3api head-object failed; success metric was not updated"
  LOCAL_SIZE="$(wc -c <"${STAGING}" | tr -d ' ')"
  [[ "${REMOTE_SIZE}" == "${LOCAL_SIZE}" ]] ||
    die "uploaded size ${REMOTE_SIZE} != local size ${LOCAL_SIZE}; success metric was not updated"

  LOCATION="${URI}"
fi

# Success metric: write a temp file in the same directory, then rename it into place.
[[ -d "${TEXTFILE_DIR}" ]] ||
  die "textfile directory does not exist: ${TEXTFILE_DIR}; backup is at ${LOCATION}, metric not updated"

SUCCESS_TS="$(date -u +%s)"
METRIC_TMP="$(mktemp "${TEXTFILE_DIR}/.kasuwa_backup.XXXXXX")" ||
  die "cannot create a temp file in ${TEXTFILE_DIR}; backup is at ${LOCATION}, metric not updated"
chmod 0644 "${METRIC_TMP}"
{
  printf '# HELP kasuwa_backup_last_success_timestamp_seconds Unix time of the last successful backup.\n'
  printf '# TYPE kasuwa_backup_last_success_timestamp_seconds gauge\n'
  printf 'kasuwa_backup_last_success_timestamp_seconds %s\n' "${SUCCESS_TS}"
} >"${METRIC_TMP}"

if ! mv -f "${METRIC_TMP}" "${TEXTFILE_DIR}/kasuwa_backup.prom"; then
  rm -f "${METRIC_TMP}"
  die "cannot publish ${TEXTFILE_DIR}/kasuwa_backup.prom; backup is at ${LOCATION}, metric not updated"
fi

BYTES="$(wc -c <"${FINAL:-${STAGING}}" 2>/dev/null | tr -d ' ' || true)"
log "backup succeeded: ${LOCATION}${BYTES:+ (${BYTES} bytes)}"
log "success metric updated: ${TEXTFILE_DIR}/kasuwa_backup.prom"
