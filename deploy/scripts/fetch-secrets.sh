#!/usr/bin/env bash
# Write the host runtime environment file from SSM Parameter Store.
#
# Reads every parameter under /kasuwa/ with decryption, maps them to compose
# environment variables and writes /opt/kasuwa/.env atomically with mode 0600.
# IMAGE_REPO, IMAGE_TAG, DOMAIN and BACKUP_BUCKET come from explicit environment
# values, SSM, the existing .env or instance discovery (in that order).
# Secret values are never printed.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

KASUWA_DIR="${KASUWA_DIR:-/opt/kasuwa}"
ENV_FILE="${ENV_FILE:-${KASUWA_DIR}/.env}"
SSM_PATH="${SSM_PATH:-/kasuwa/}"
SSM_PREFIX="${SSM_PATH%/}/"
BUCKET_PREFIX="${BUCKET_PREFIX:-kasuwa-ledger}"

umask 077

log() { printf '%s [fetch-secrets] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

command -v aws >/dev/null 2>&1 || die "aws CLI is required"
command -v jq >/dev/null 2>&1 || die "jq is required"
command -v base64 >/dev/null 2>&1 || die "base64 is required"
command -v git >/dev/null 2>&1 || true

install -d -m 0755 "$KASUWA_DIR" || die "cannot create $KASUWA_DIR"

# Preserve values from the existing file (for example BACKUP_PREFIX or a generated
# Grafana password) without executing it as shell code.
declare -A EXISTING=()
if [[ -r "$ENV_FILE" ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      EXISTING["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"
    fi
  done < "$ENV_FILE"
fi

params_json="$(aws ssm get-parameters-by-path \
  --path "$SSM_PATH" \
  --recursive \
  --with-decryption \
  --output json)" || die "failed to read SSM parameters under $SSM_PATH"

param_count="$(jq -r '.Parameters | length' <<<"$params_json" 2>/dev/null || true)"
[[ "$param_count" =~ ^[0-9]+$ ]] || die "SSM returned an invalid response for $SSM_PATH"
(( param_count > 0 )) || die "no SSM parameters found under $SSM_PATH"
log "read $param_count parameter(s) from SSM under $SSM_PATH"

declare -A SSM_ENV=()
while IFS=$'\t' read -r name_b64 value_b64; do
  [[ -n "${name_b64:-}" ]] || continue
  param_name="$(printf '%s' "$name_b64" | base64 -d)"
  param_value="$(printf '%s' "$value_b64" | base64 -d)"

  case "$param_name" in
    "${SSM_PREFIX}duckdns_token")
      # Host-only secret read directly by cloud-init; never expose it to containers.
      continue
      ;;
    "${SSM_PREFIX}db_password") env_key="POSTGRES_PASSWORD" ;;
    "${SSM_PREFIX}db_user") env_key="POSTGRES_USER" ;;
    "${SSM_PREFIX}db_name") env_key="POSTGRES_DB" ;;
    "${SSM_PREFIX}secret_key") env_key="SECRET_KEY" ;;
    "${SSM_PREFIX}grafana_admin_password") env_key="GRAFANA_ADMIN_PASSWORD" ;;
    "${SSM_PREFIX}grafana_admin_user") env_key="GRAFANA_ADMIN_USER" ;;
    "${SSM_PREFIX}domain") env_key="DOMAIN" ;;
    "${SSM_PREFIX}backup_bucket") env_key="BACKUP_BUCKET" ;;
    "${SSM_PREFIX}image_repo") env_key="IMAGE_REPO" ;;
    *)
      [[ "$param_name" == "${SSM_PREFIX}"* ]] || die "unexpected SSM parameter path: $param_name"
      raw_key="${param_name#"$SSM_PREFIX"}"
      env_key="$(printf '%s' "$raw_key" | tr '[:lower:]' '[:upper:]' |
        sed 's/[^A-Z0-9_]/_/g; s/^_*//; s/_*$//')"
      ;;
  esac
  [[ "$env_key" =~ ^[A-Z_][A-Z0-9_]*$ ]] ||
    die "cannot map SSM parameter $param_name to an environment variable"
  SSM_ENV["$env_key"]="$param_value"
done < <(jq -r '.Parameters[] | [(.Name | @base64), (.Value | @base64)] | @tsv' <<<"$params_json")

discover_image_repo() {
  local remote rest
  command -v git >/dev/null 2>&1 || return 1
  remote="$(git -C "$REPO_ROOT" remote get-url origin 2>/dev/null || true)"
  [[ -n "$remote" ]] || return 1
  case "$remote" in
    https://github.com/*) rest="${remote#https://github.com/}" ;;
    git@github.com:*) rest="${remote#git@github.com:}" ;;
    ssh://git@github.com/*) rest="${remote#ssh://git@github.com/}" ;;
    *) return 1 ;;
  esac
  rest="${rest%.git}"
  [[ "$rest" == */* ]] || return 1
  printf 'ghcr.io/%s\n' "$(printf '%s' "$rest" | tr '[:upper:]' '[:lower:]')"
}

discover_image_tag() {
  local sha
  command -v git >/dev/null 2>&1 || return 1
  sha="$(git -C "$REPO_ROOT" rev-parse --verify HEAD 2>/dev/null || true)"
  [[ -n "$sha" ]] || return 1
  printf 'sha-%s\n' "$sha"
}

discover_domain() {
  local helper="/usr/local/bin/kasuwa-duckdns-update.sh" subdomain
  [[ -r "$helper" ]] || return 1
  subdomain="$(sed -n "s/^[[:space:]]*readonly SUBDOMAIN='\\([^']*\\)'.*/\\1/p" "$helper" |
    head -n 1 || true)"
  [[ -n "$subdomain" ]] || return 1
  printf '%s.duckdns.org\n' "$subdomain"
}

discover_backup_bucket() {
  local account
  account="$(aws sts get-caller-identity --query Account --output text 2>/dev/null || true)"
  [[ "$account" =~ ^[0-9]{12}$ ]] || return 1
  printf '%s-backups-%s\n' "$BUCKET_PREFIX" "$account"
}

pick() {
  local key="$1" explicit="${2:-}" discovered="${3:-}"
  if [[ -n "$explicit" ]]; then
    printf '%s' "$explicit"
  elif [[ -n "${SSM_ENV[$key]:-}" ]]; then
    printf '%s' "${SSM_ENV[$key]}"
  elif [[ -n "${EXISTING[$key]:-}" ]]; then
    printf '%s' "${EXISTING[$key]}"
  else
    printf '%s' "$discovered"
  fi
}

value_or() {
  local key="$1" default="$2"
  if [[ -n "${SSM_ENV[$key]:-}" ]]; then
    printf '%s' "${SSM_ENV[$key]}"
  elif [[ -n "${EXISTING[$key]:-}" ]]; then
    printf '%s' "${EXISTING[$key]}"
  else
    printf '%s' "$default"
  fi
}

explicit_image_repo="${IMAGE_REPO:-}"
explicit_image_tag="${IMAGE_TAG:-}"
explicit_domain="${DOMAIN:-}"
explicit_backup_bucket="${BACKUP_BUCKET:-}"

image_repo="$(pick IMAGE_REPO "$explicit_image_repo" "")"
if [[ -z "$image_repo" ]]; then
  image_repo="$(discover_image_repo || true)"
fi
[[ -n "$image_repo" ]] ||
  die "IMAGE_REPO could not be determined; pass IMAGE_REPO or store ${SSM_PREFIX}image_repo"

image_tag="$(pick IMAGE_TAG "$explicit_image_tag" "")"
if [[ -z "$image_tag" ]]; then
  image_tag="$(discover_image_tag || true)"
fi
[[ -n "$image_tag" ]] ||
  die "IMAGE_TAG could not be determined; pass IMAGE_TAG to fetch-secrets.sh"

domain="$(pick DOMAIN "$explicit_domain" "")"
if [[ -z "$domain" ]]; then
  domain="$(discover_domain || true)"
fi
[[ -n "$domain" ]] ||
  die "DOMAIN could not be determined; pass DOMAIN, store ${SSM_PREFIX}domain or install the DuckDNS helper"
[[ "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] ||
  die "DOMAIN is not a valid hostname: $domain"

backup_bucket="$(pick BACKUP_BUCKET "$explicit_backup_bucket" "")"
if [[ -z "$backup_bucket" ]]; then
  backup_bucket="$(discover_backup_bucket || true)"
fi
[[ -n "$backup_bucket" ]] ||
  die "BACKUP_BUCKET could not be determined; pass BACKUP_BUCKET or store ${SSM_PREFIX}backup_bucket"

postgres_password="${SSM_ENV[POSTGRES_PASSWORD]:-}"
[[ -n "$postgres_password" ]] ||
  die "SSM parameter ${SSM_PREFIX}db_password is required"
secret_key="${SSM_ENV[SECRET_KEY]:-}"
[[ -n "$secret_key" ]] ||
  die "SSM parameter ${SSM_PREFIX}secret_key is required"

grafana_password="$(value_or GRAFANA_ADMIN_PASSWORD "")"
if [[ -z "$grafana_password" ]]; then
  grafana_password="$(od -An -tx1 -N24 /dev/urandom | tr -d ' \n')"
  [[ -n "$grafana_password" ]] || die "could not generate GRAFANA_ADMIN_PASSWORD"
  log "GRAFANA_ADMIN_PASSWORD not in SSM or existing env; generated one in $ENV_FILE"
fi

declare -A OUT=()
OUT[IMAGE_REPO]="$image_repo"
OUT[IMAGE_TAG]="$image_tag"
OUT[DOMAIN]="$domain"
OUT[BACKUP_BUCKET]="$backup_bucket"
OUT[POSTGRES_DB]="$(value_or POSTGRES_DB kasuwa)"
OUT[POSTGRES_USER]="$(value_or POSTGRES_USER kasuwa)"
OUT[POSTGRES_PASSWORD]="$postgres_password"
OUT[SECRET_KEY]="$secret_key"
OUT[GRAFANA_ADMIN_USER]="$(value_or GRAFANA_ADMIN_USER admin)"
OUT[GRAFANA_ADMIN_PASSWORD]="$grafana_password"
OUT[GRAFANA_ROOT_URL]="$(value_or GRAFANA_ROOT_URL "https://${domain}")"
OUT[ENVIRONMENT]="$(value_or ENVIRONMENT production)"
OUT[LOG_LEVEL]="$(value_or LOG_LEVEL INFO)"
OUT[BREAK_RELEASE]="$(value_or BREAK_RELEASE false)"

FIXED_KEYS=(
  IMAGE_REPO
  IMAGE_TAG
  DOMAIN
  BACKUP_BUCKET
  POSTGRES_DB
  POSTGRES_USER
  POSTGRES_PASSWORD
  SECRET_KEY
  GRAFANA_ADMIN_USER
  GRAFANA_ADMIN_PASSWORD
  GRAFANA_ROOT_URL
  ENVIRONMENT
  LOG_LEVEL
  BREAK_RELEASE
)

declare -A EXTRA_KEYS=()
for key in "${!EXISTING[@]}"; do
  [[ -n "${OUT[$key]+x}" ]] || EXTRA_KEYS["$key"]=1
done
for key in "${!SSM_ENV[@]}"; do
  [[ -n "${OUT[$key]+x}" ]] || EXTRA_KEYS["$key"]=1
done

write_env_var() {
  local key="$1" value="$2"
  [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || die "refusing invalid environment variable name: $key"
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] ||
    die "refusing multi-line value for $key"
  printf '%s=%s\n' "$key" "$value"
}

TMP_FILE="$(mktemp "${KASUWA_DIR}/.env.XXXXXX")" || die "cannot create a temp file in $KASUWA_DIR"
cleanup() { if [[ -n "${TMP_FILE:-}" ]]; then rm -f "$TMP_FILE"; fi; }
trap cleanup EXIT

{
  printf '%s\n' "# Generated by deploy/scripts/fetch-secrets.sh. Mode 600. Do not edit by hand."
  for key in "${FIXED_KEYS[@]}"; do
    write_env_var "$key" "${OUT[$key]}"
  done
  if (( ${#EXTRA_KEYS[@]} > 0 )); then
    while IFS= read -r key; do
      [[ -n "$key" ]] || continue
      if [[ -n "${SSM_ENV[$key]+x}" ]]; then
        write_env_var "$key" "${SSM_ENV[$key]}"
      else
        write_env_var "$key" "${EXISTING[$key]}"
      fi
    done < <(printf '%s\n' "${!EXTRA_KEYS[@]}" | sort)
  fi
} >"$TMP_FILE"

chmod 0600 "$TMP_FILE" || die "cannot chmod $TMP_FILE"
mv -f "$TMP_FILE" "$ENV_FILE" || die "cannot install $ENV_FILE"
TMP_FILE=""
chmod 0600 "$ENV_FILE" || die "cannot chmod $ENV_FILE"
log "wrote $ENV_FILE (mode 600)"
