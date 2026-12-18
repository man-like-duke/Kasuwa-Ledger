#!/usr/bin/env bash
# Deploy an immutable image tag on the production host.
#
# Run as root from the checked-out repository (the SSM Run Command clones the
# public repository to /opt/kasuwa/repo, fetches the commit matching the tag and
# invokes this script from there). The script never changes git state itself.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"
DEPLOY_DIR="${REPO_ROOT}/deploy"
NGINX_DIR="${DEPLOY_DIR}/nginx"

KASUWA_DIR="${KASUWA_DIR:-/opt/kasuwa}"
ENV_FILE="${ENV_FILE:-${KASUWA_DIR}/.env}"
PREVIOUS_TAG_FILE="${PREVIOUS_TAG_FILE:-${KASUWA_DIR}/.previous_tag}"
LETSENCRYPT_DIR="${LETSENCRYPT_DIR:-/etc/letsencrypt}"
NGINX_SITE_AVAILABLE="${NGINX_SITE_AVAILABLE:-/etc/nginx/sites-available/kasuwa.conf}"
NGINX_SITE_ENABLED="${NGINX_SITE_ENABLED:-/etc/nginx/sites-enabled/kasuwa.conf}"
NGINX_LIMITS_CONF="${NGINX_LIMITS_CONF:-/etc/nginx/conf.d/kasuwa-limits.conf}"
NGINX_DEFAULT_SITE="${NGINX_DEFAULT_SITE:-/etc/nginx/sites-enabled/default}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-180}"

log() { printf '%s [deploy] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

if [[ $# -ne 1 || -z "${1:-}" ]]; then
  printf 'usage: %s <sha-40hex-tag>\n' "$(basename "$0")" >&2
  exit 1
fi

TAG="$1"
if [[ ! "$TAG" =~ ^sha-[0-9a-f]{40}$ ]]; then
  die "invalid image tag '$TAG': expected sha-<40 lowercase hex characters>"
fi

[[ "$HEALTH_TIMEOUT" =~ ^[0-9]+$ && "$HEALTH_TIMEOUT" -gt 0 ]] ||
  die "HEALTH_TIMEOUT must be a positive integer"

compose() {
  KASUWA_ENV_FILE="$ENV_FILE" docker compose \
    --project-directory "$DEPLOY_DIR" \
    --env-file "$ENV_FILE" \
    -f "${DEPLOY_DIR}/compose.yml" "$@"
}

env_value() {
  local key="$1" file="${2:-$ENV_FILE}" line
  [[ -r "$file" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    if [[ "$line" == "${key}="* ]]; then
      printf '%s' "${line#*=}"
      return 0
    fi
  done < "$file"
  return 1
}

record_previous_tag() {
  if [[ "${KASUWA_SKIP_PREVIOUS_TAG:-}" == "1" || "${KASUWA_SKIP_PREVIOUS_TAG:-}" == "true" ]]; then
    log "skipping .previous_tag update (rollback)"
    return 0
  fi

  local cid image tag tmp
  cid="$(docker ps \
    --filter 'label=com.docker.compose.project=kasuwa-ledger' \
    --filter 'label=com.docker.compose.service=api' \
    --filter 'status=running' \
    --quiet | head -n 1 || true)"
  if [[ -z "$cid" ]]; then
    log "no running api container; not recording a previous tag"
    return 0
  fi

  image="$(docker inspect --format '{{.Config.Image}}' "$cid" 2>/dev/null || true)"
  tag="${image##*:}"
  if [[ ! "$tag" =~ ^sha-[0-9a-f]{40}$ ]]; then
    log "WARNING: running api image tag '${tag}' is not a sha tag; not updating $PREVIOUS_TAG_FILE"
    return 0
  fi

  install -d -m 0755 "$(dirname "$PREVIOUS_TAG_FILE")" ||
    die "cannot create $(dirname "$PREVIOUS_TAG_FILE")"
  tmp="$(mktemp "${PREVIOUS_TAG_FILE}.XXXXXX")" ||
    die "cannot create a temp file for $PREVIOUS_TAG_FILE"
  printf '%s\n' "$tag" >"$tmp" || { rm -f "$tmp"; die "cannot write $tmp"; }
  chmod 0644 "$tmp" || { rm -f "$tmp"; die "cannot chmod $tmp"; }
  mv -f "$tmp" "$PREVIOUS_TAG_FILE" || { rm -f "$tmp"; die "cannot install $PREVIOUS_TAG_FILE"; }
  log "recorded previous tag $tag"
}

install_nginx_config() {
  local template="$1" rendered
  [[ -r "$template" ]] || die "nginx template not found: $template"
  [[ -r "${NGINX_DIR}/kasuwa-limits.conf" ]] ||
    die "nginx limits config not found: ${NGINX_DIR}/kasuwa-limits.conf"

  rendered="$(mktemp)" || die "cannot create a temp file for nginx config"
  if ! DOMAIN="$DOMAIN_VALUE" envsubst "\${DOMAIN}" <"$template" >"$rendered"; then
    rm -f "$rendered"
    die "failed to render $template"
  fi
  if grep -qF "\${DOMAIN}" "$rendered"; then
    rm -f "$rendered"
    die "unrendered \${DOMAIN} placeholder left in $template"
  fi

  mkdir -p "$(dirname "$NGINX_SITE_AVAILABLE")" "$(dirname "$NGINX_SITE_ENABLED")" \
    "$(dirname "$NGINX_LIMITS_CONF")" || { rm -f "$rendered"; die "cannot create nginx directories"; }
  install -m 0644 "$rendered" "$NGINX_SITE_AVAILABLE" ||
    { rm -f "$rendered"; die "cannot install $NGINX_SITE_AVAILABLE"; }
  rm -f "$rendered"

  install -m 0644 "${NGINX_DIR}/kasuwa-limits.conf" "$NGINX_LIMITS_CONF" ||
    die "cannot install $NGINX_LIMITS_CONF"
  ln -sfn "$NGINX_SITE_AVAILABLE" "$NGINX_SITE_ENABLED" ||
    die "cannot link $NGINX_SITE_ENABLED"
  rm -f "$NGINX_DEFAULT_SITE"
  log "installed $(basename "$template") for $DOMAIN_VALUE"
}

reload_nginx() {
  nginx -t || die "nginx -t failed; not reloading nginx"
  systemctl enable nginx >/dev/null 2>&1 || die "cannot enable nginx"
  if systemctl is-active --quiet nginx; then
    systemctl reload nginx || die "cannot reload nginx"
  else
    systemctl start nginx || die "cannot start nginx"
  fi
}

wait_for_api_healthy() {
  local deadline cid status healthy=0
  deadline=$((SECONDS + HEALTH_TIMEOUT))

  while (( SECONDS < deadline )); do
    cid="$(compose ps -q api 2>/dev/null | head -n 1 || true)"
    if [[ -n "$cid" ]]; then
      status="$(docker inspect --format \
        '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' \
        "$cid" 2>/dev/null || true)"
      case "$status" in
        healthy)
          healthy=1
          break
          ;;
        exited | dead)
          compose logs --tail=50 api >&2 || true
          die "api container stopped before becoming healthy (status: $status)"
          ;;
      esac
    fi
    sleep 2
  done

  if [[ "$healthy" -ne 1 ]]; then
    compose logs --tail=50 api >&2 || true
    die "timed out after ${HEALTH_TIMEOUT}s waiting for api to become healthy"
  fi
}

command -v docker >/dev/null 2>&1 || die "docker is required"
command -v nginx >/dev/null 2>&1 || die "nginx is required"
command -v systemctl >/dev/null 2>&1 || die "systemctl is required"
command -v envsubst >/dev/null 2>&1 || die "envsubst is required (install gettext-base)"

record_previous_tag

log "fetching runtime configuration for $TAG"
IMAGE_TAG="$TAG" \
  IMAGE_REPO="${IMAGE_REPO:-}" \
  DOMAIN="${DOMAIN:-}" \
  BACKUP_BUCKET="${BACKUP_BUCKET:-}" \
  KASUWA_DIR="$KASUWA_DIR" \
  ENV_FILE="$ENV_FILE" \
  bash "${SCRIPT_DIR}/fetch-secrets.sh"

DOMAIN_VALUE="$(env_value DOMAIN || true)"
[[ -n "$DOMAIN_VALUE" ]] || die "DOMAIN is missing from $ENV_FILE"
[[ "$DOMAIN_VALUE" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] ||
  die "invalid DOMAIN in $ENV_FILE: $DOMAIN_VALUE"

CERT_FILE="${LETSENCRYPT_DIR}/live/${DOMAIN_VALUE}/fullchain.pem"
KEY_FILE="${LETSENCRYPT_DIR}/live/${DOMAIN_VALUE}/privkey.pem"
if [[ -s "$CERT_FILE" && -s "$KEY_FILE" ]]; then
  NGINX_TEMPLATE="${NGINX_DIR}/kasuwa-https.conf.template"
else
  NGINX_TEMPLATE="${NGINX_DIR}/kasuwa-http.conf.template"
fi

install_nginx_config "$NGINX_TEMPLATE"
reload_nginx

log "pulling compose images"
compose pull || die "docker compose pull failed"

log "starting compose stack"
compose up -d || die "docker compose up failed"

log "waiting for api to become healthy (timeout ${HEALTH_TIMEOUT}s)"
wait_for_api_healthy
log "api is healthy"

log "installing systemd backup units"
install -m 0644 "${DEPLOY_DIR}/systemd/kasuwa-backup.service" \
  /etc/systemd/system/kasuwa-backup.service ||
  die "cannot install kasuwa-backup.service"
install -m 0644 "${DEPLOY_DIR}/systemd/kasuwa-backup.timer" \
  /etc/systemd/system/kasuwa-backup.timer ||
  die "cannot install kasuwa-backup.timer"
systemctl daemon-reload || die "systemctl daemon-reload failed"
systemctl enable --now kasuwa-backup.timer || die "cannot enable kasuwa-backup.timer"

log "deploy succeeded: $TAG"
