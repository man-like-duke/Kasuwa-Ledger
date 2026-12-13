#!/usr/bin/env bash
# Alert drill: prove that KasuwaApiDown fires when the API stops and resolves when it returns.
#
# Prometheus is not published, so every query runs through
# `docker compose exec -T prometheus wget` from inside the compose network.
#
# Usage (from anywhere):
#   bash deploy/scripts/alert-drill.sh
#   POLL_SECONDS=2 FIRE_TIMEOUT=300 bash deploy/scripts/alert-drill.sh
#
# Exit codes: 0 drill passed, 1 drill failed or the stack was not ready.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"
cd "${REPO_ROOT}"

COMPOSE_FILE="${COMPOSE_FILE:-deploy/compose.yml}"
COMPOSE=(docker compose -f "${COMPOSE_FILE}")

PROM_BASE="${PROM_BASE:-http://127.0.0.1:9090}"
POLL_SECONDS="${POLL_SECONDS:-5}"
FIRE_TIMEOUT="${FIRE_TIMEOUT:-240}"
RESOLVE_TIMEOUT="${RESOLVE_TIMEOUT:-240}"

# URL-encoded form of: ALERTS{alertname="KasuwaApiDown",alertstate="firing"}
FIRING_QUERY='ALERTS%7Balertname%3D%22KasuwaApiDown%22%2Calertstate%3D%22firing%22%7D'

API_STOPPED=0

log() { printf '[drill] %s\n' "$*" >&2; }

cleanup() {
  if [[ "${API_STOPPED}" -eq 1 ]]; then
    log "cleanup: starting api again"
    "${COMPOSE[@]}" up -d --no-deps --no-recreate api >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

prom_get() {
  "${COMPOSE[@]}" exec -T prometheus /bin/wget -q -O - "${PROM_BASE}$1"
}

prom_ready() {
  prom_get "/-/ready" >/dev/null 2>&1
}

# 0 = firing, 1 = not firing. An unparseable response is treated as not firing
# and is logged so a broken query cannot be mistaken for a resolved alert.
alert_firing() {
  local body
  body="$(prom_get "/api/v1/query?query=${FIRING_QUERY}")"
  case "${body}" in
    *'"result":[]'*) return 1 ;;
    *'"result":['*) return 0 ;;
    *)
      log "unexpected Prometheus response: ${body}"
      return 1
      ;;
  esac
}

# wait_for_state firing|resolved TIMEOUT LABEL
wait_for_state() {
  local want="$1" timeout="$2" label="$3"
  local deadline=$((SECONDS + timeout))

  while ((SECONDS < deadline)); do
    if [[ "${want}" == "firing" ]]; then
      if alert_firing; then
        log "${label}: firing (${SECONDS}s)"
        return 0
      fi
    else
      if ! alert_firing; then
        log "${label}: resolved (${SECONDS}s)"
        return 0
      fi
    fi
    sleep "${POLL_SECONDS}"
  done

  return 1
}

log "checking that Prometheus is reachable inside the compose network"
if ! prom_ready; then
  log "Prometheus is not reachable. Start the stack first (make up)."
  exit 1
fi

if alert_firing; then
  log "KasuwaApiDown is already firing before the drill; fix that first."
  exit 1
fi

log "stopping api"
"${COMPOSE[@]}" stop api
API_STOPPED=1

if ! wait_for_state firing "${FIRE_TIMEOUT}" "KasuwaApiDown"; then
  log "KasuwaApiDown did not fire within ${FIRE_TIMEOUT}s"
  exit 1
fi

log "starting api"
"${COMPOSE[@]}" up -d --no-deps --no-recreate api
API_STOPPED=0

if ! wait_for_state resolved "${RESOLVE_TIMEOUT}" "KasuwaApiDown"; then
  log "KasuwaApiDown did not resolve within ${RESOLVE_TIMEOUT}s"
  exit 1
fi

log "drill passed"
