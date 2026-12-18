#!/usr/bin/env bash
# End-to-end smoke test for a deployed Kasuwa Ledger instance.
#
# Checks /health and /ready, creates a product, reads it back and deletes it.
# Set CURL_INSECURE=true to accept a Let's Encrypt staging certificate.
set -euo pipefail

log() { printf '[smoke-test] %s\n' "$*"; }
err() { printf '[smoke-test] ERROR: %s\n' "$*" >&2; }
die() { err "$*"; exit 1; }

if [[ $# -ne 1 || -z "${1:-}" ]]; then
  printf 'usage: %s <base-url>\n' "$(basename "$0")" >&2
  exit 1
fi
BASE_URL="${1%/}"
[[ "$BASE_URL" =~ ^https?://[^[:space:]]+$ ]] ||
  die "base URL must start with http:// or https://"

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v jq >/dev/null 2>&1 || die "jq is required"

CURL_ARGS=(--silent --show-error --max-time 15)
if [[ "${CURL_INSECURE:-false}" == "true" ]]; then
  CURL_ARGS+=(--insecure)
  log "TLS certificate verification disabled (CURL_INSECURE=true)"
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kasuwa-smoke.XXXXXX")" || die "cannot create temp dir"
BODY_FILE="${TMP_DIR}/body"
PRODUCT_ID=""
PRODUCT_DELETED=0

cleanup() {
  if [[ -n "$PRODUCT_ID" && "$PRODUCT_DELETED" -eq 0 ]]; then
    err "cleanup: deleting leftover product $PRODUCT_ID"
    curl "${CURL_ARGS[@]}" --request DELETE --output /dev/null \
      "${BASE_URL}/products/${PRODUCT_ID}" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

request() {
  local method="$1" path="$2" expected="$3" status
  shift 3
  log "${method} ${path} (expect HTTP ${expected})"
  if ! status="$(curl "${CURL_ARGS[@]}" --request "$method" \
    --output "$BODY_FILE" --write-out '%{http_code}' "$@" "${BASE_URL}${path}")"; then
    die "${method} ${path} failed: curl could not complete the request"
  fi
  if [[ "$status" != "$expected" ]]; then
    err "${method} ${path} returned HTTP ${status}, expected ${expected}"
    if [[ -s "$BODY_FILE" ]]; then
      err "response body: $(tr '\n' ' ' <"$BODY_FILE" | cut -c1-500)"
    fi
    exit 1
  fi
  log "${method} ${path} -> HTTP ${status} PASS"
}

log "base URL: $BASE_URL"

request GET /health 200
health_status="$(jq -r '.status // empty' "$BODY_FILE" 2>/dev/null || true)"
[[ "$health_status" == "ok" ]] || die "/health response did not contain status=ok"
log "health check PASS"

request GET /ready 200
ready_status="$(jq -r '.status // empty' "$BODY_FILE" 2>/dev/null || true)"
ready_db="$(jq -r '.database // empty' "$BODY_FILE" 2>/dev/null || true)"
[[ "$ready_status" == "ready" && "$ready_db" == "ok" ]] ||
  die "/ready response did not contain status=ready and database=ok"
log "readiness check PASS"

SKU="SMOKE-$(date -u +%Y%m%dT%H%M%SZ)-$$"
NAME="Kasuwa smoke test $SKU"
PAYLOAD="$(jq -cn --arg name "$NAME" --arg sku "$SKU" \
  '{name:$name, sku:$sku, unit_price:1.25, stock_qty:0}')" ||
  die "could not build product payload"

request POST /products 201 \
  --header 'Content-Type: application/json' \
  --data "$PAYLOAD"
PRODUCT_ID="$(jq -r '.id // empty' "$BODY_FILE" 2>/dev/null || true)"
[[ "$PRODUCT_ID" =~ ^[0-9]+$ ]] ||
  die "create product response did not contain a numeric id"
log "created product id $PRODUCT_ID"

request GET "/products/${PRODUCT_ID}" 200
read_name="$(jq -r '.name // empty' "$BODY_FILE" 2>/dev/null || true)"
read_sku="$(jq -r '.sku // empty' "$BODY_FILE" 2>/dev/null || true)"
if [[ "$read_name" != "$NAME" || "$read_sku" != "$SKU" ]]; then
  die "read-back product does not match the product that was created"
fi
log "read-back product matches PASS"

request DELETE "/products/${PRODUCT_ID}" 204
PRODUCT_DELETED=1
log "deleted product id $PRODUCT_ID"
log "SMOKE TEST PASS"
