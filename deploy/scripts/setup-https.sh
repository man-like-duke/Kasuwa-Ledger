#!/usr/bin/env bash
# Obtain a Let's Encrypt certificate and switch Nginx to HTTPS.
#
# Run once by the operator in an SSM session after the first deploy:
#   sudo bash /opt/kasuwa/repo/deploy/scripts/setup-https.sh
#
# CERTBOT_STAGING defaults to true so repeated runs do not exhaust the
# Let's Encrypt production rate limit. Set CERTBOT_STAGING=false only for the
# final production run.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"
DEPLOY_DIR="${REPO_ROOT}/deploy"
NGINX_DIR="${DEPLOY_DIR}/nginx"

KASUWA_DIR="${KASUWA_DIR:-/opt/kasuwa}"
ENV_FILE="${ENV_FILE:-${KASUWA_DIR}/.env}"
LETSENCRYPT_DIR="${LETSENCRYPT_DIR:-/etc/letsencrypt}"
NGINX_SITE_AVAILABLE="${NGINX_SITE_AVAILABLE:-/etc/nginx/sites-available/kasuwa.conf}"
NGINX_SITE_ENABLED="${NGINX_SITE_ENABLED:-/etc/nginx/sites-enabled/kasuwa.conf}"
NGINX_LIMITS_CONF="${NGINX_LIMITS_CONF:-/etc/nginx/conf.d/kasuwa-limits.conf}"
NGINX_DEFAULT_SITE="${NGINX_DEFAULT_SITE:-/etc/nginx/sites-enabled/default}"
WEBROOT_DIR="${WEBROOT_DIR:-/var/www/certbot}"
CERTBOT_STAGING="${CERTBOT_STAGING:-true}"

log() { printf '%s [setup-https] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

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

command -v nginx >/dev/null 2>&1 || die "nginx is required"
command -v systemctl >/dev/null 2>&1 || die "systemctl is required"
command -v certbot >/dev/null 2>&1 || die "certbot is required"
command -v envsubst >/dev/null 2>&1 || die "envsubst is required (install gettext-base)"
command -v openssl >/dev/null 2>&1 || die "openssl is required"

DOMAIN="${DOMAIN:-$(env_value DOMAIN || true)}"
[[ -n "$DOMAIN" ]] || die "DOMAIN is missing; run deploy.sh first or pass DOMAIN"
[[ "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] ||
  die "invalid domain: $DOMAIN"

CERTBOT_STAGING="${CERTBOT_STAGING,,}"
case "$CERTBOT_STAGING" in
  true | false) ;;
  *) die "CERTBOT_STAGING must be 'true' or 'false' (got '$CERTBOT_STAGING')" ;;
esac

install_nginx_config() {
  local template="$1" rendered
  [[ -r "$template" ]] || die "nginx template not found: $template"
  [[ -r "${NGINX_DIR}/kasuwa-limits.conf" ]] ||
    die "nginx limits config not found: ${NGINX_DIR}/kasuwa-limits.conf"

  rendered="$(mktemp)" || die "cannot create a temp file for nginx config"
  if ! DOMAIN="$DOMAIN" envsubst "\${DOMAIN}" <"$template" >"$rendered"; then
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
  log "installed $(basename "$template") for $DOMAIN"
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

request_certificate() {
  local -a args=(certonly --webroot -w "$WEBROOT_DIR" --non-interactive --agree-tos -d "$DOMAIN")
  if [[ -n "${CERTBOT_EMAIL:-}" ]]; then
    args+=(--email "$CERTBOT_EMAIL")
  else
    args+=(--register-unsafely-without-email)
  fi
  if [[ "$CERTBOT_STAGING" == "true" ]]; then
    args+=(--staging)
  fi
  log "requesting certificate with certbot (staging=$CERTBOT_STAGING)"
  certbot "${args[@]}" || die "certbot certificate request failed"
}

log "waiting for DNS before requesting a certificate"
bash "${SCRIPT_DIR}/wait-for-dns.sh" "$DOMAIN"

if [[ "$CERTBOT_STAGING" == "true" ]]; then
  log "CERTBOT_STAGING=true (default): using Let's Encrypt staging; set CERTBOT_STAGING=false for production"
fi

install -d -m 0755 "$WEBROOT_DIR" || die "cannot create $WEBROOT_DIR"
install_nginx_config "${NGINX_DIR}/kasuwa-http.conf.template"

# The first deploy already started nginx with the HTTP template. Start it here
# only if it was stopped, so the ACME challenge on port 80 is reachable.
if ! systemctl is-active --quiet nginx; then
  nginx -t || die "nginx -t failed on the HTTP template"
  systemctl start nginx || die "cannot start nginx for the ACME challenge"
fi

CERT_FILE="${LETSENCRYPT_DIR}/live/${DOMAIN}/fullchain.pem"
KEY_FILE="${LETSENCRYPT_DIR}/live/${DOMAIN}/privkey.pem"
REQUEST_NEEDED=true

if [[ -s "$CERT_FILE" && -s "$KEY_FILE" ]]; then
  issuer="$(openssl x509 -in "$CERT_FILE" -noout -issuer 2>/dev/null || true)"
  if [[ "$issuer" == *STAGING* || "$issuer" == *staging* ]]; then
    EXISTING_IS_STAGING=true
  else
    EXISTING_IS_STAGING=false
  fi

  if [[ "$CERTBOT_STAGING" == "true" ]]; then
    if [[ "$EXISTING_IS_STAGING" == "true" ]]; then
      log "a staging certificate already exists for $DOMAIN; skipping certbot request"
    else
      log "a production certificate already exists for $DOMAIN; keeping it instead of replacing it with staging"
    fi
    REQUEST_NEEDED=false
  elif [[ "$EXISTING_IS_STAGING" == "true" ]]; then
    log "existing certificate for $DOMAIN is from staging; removing it before requesting production"
    certbot delete --cert-name "$DOMAIN" --non-interactive ||
      die "could not remove the staging certificate for $DOMAIN"
  else
    log "a production certificate already exists for $DOMAIN; skipping certbot request"
    REQUEST_NEEDED=false
  fi
fi

if [[ "$REQUEST_NEEDED" == "true" ]]; then
  request_certificate
fi

[[ -s "$CERT_FILE" && -s "$KEY_FILE" ]] ||
  die "certificate files were not created at ${LETSENCRYPT_DIR}/live/${DOMAIN}/"

install_nginx_config "${NGINX_DIR}/kasuwa-https.conf.template"
reload_nginx

log "testing certificate renewal with certbot renew --dry-run"
certbot renew --dry-run || die "certbot renew --dry-run failed"

log "HTTPS setup complete for $DOMAIN (staging=$CERTBOT_STAGING)"
