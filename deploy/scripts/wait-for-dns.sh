#!/usr/bin/env bash
# Wait until <domain> resolves to this instance's current public IPv4 address.
# The public IP is read from EC2 Instance Metadata Service v2 (IMDSv2).
set -euo pipefail

log() { printf '%s [wait-for-dns] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

if [[ $# -ne 1 || -z "${1:-}" ]]; then
  printf 'usage: %s <domain>\n' "$(basename "$0")" >&2
  exit 1
fi
DOMAIN="$1"
[[ "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] ||
  die "invalid domain: $DOMAIN"

TIMEOUT_SECONDS="${KASUWA_DNS_TIMEOUT:-300}"
[[ "$TIMEOUT_SECONDS" =~ ^[0-9]+$ ]] ||
  die "KASUWA_DNS_TIMEOUT must be a whole number of seconds"
POLL_SECONDS="${KASUWA_DNS_POLL:-5}"
[[ "$POLL_SECONDS" =~ ^[0-9]+$ && "$POLL_SECONDS" -gt 0 ]] ||
  die "KASUWA_DNS_POLL must be a positive integer"
IMDS_BASE="${IMDS_BASE:-http://169.254.169.254}"

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v getent >/dev/null 2>&1 || die "getent is required"

token="$(curl -fsS --max-time 5 -X PUT "${IMDS_BASE}/latest/api/token" \
  -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')" ||
  die "could not obtain an IMDSv2 token"
instance_ip="$(curl -fsS --max-time 5 \
  -H "X-aws-ec2-metadata-token: ${token}" \
  "${IMDS_BASE}/latest/meta-data/public-ipv4")" ||
  die "could not read the instance public IPv4 from IMDS"
[[ "$instance_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] ||
  die "IMDS returned an invalid public IPv4 address: $instance_ip"

deadline=$((SECONDS + TIMEOUT_SECONDS))
log "waiting up to ${TIMEOUT_SECONDS}s for $DOMAIN to resolve to $instance_ip"
while true; do
  resolved="$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk '{print $1}' | sort -u || true)"
  if printf '%s\n' "$resolved" | grep -qxF -- "$instance_ip"; then
    log "DNS for $DOMAIN resolves to $instance_ip"
    exit 0
  fi
  if (( SECONDS >= deadline )); then
    if [[ -n "$resolved" ]]; then
      log "ERROR: timed out after ${TIMEOUT_SECONDS}s; $DOMAIN currently resolves to: $(printf '%s' "$resolved" | tr '\n' ' ')"
    else
      log "ERROR: timed out after ${TIMEOUT_SECONDS}s; $DOMAIN did not resolve"
    fi
    exit 1
  fi
  sleep "$POLL_SECONDS"
done
