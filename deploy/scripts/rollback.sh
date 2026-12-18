#!/usr/bin/env bash
# Roll back to the tag recorded in /opt/kasuwa/.previous_tag.
#
# The tag embeds the commit SHA (sha-<40 hex>). The repository is checked out at
# that commit so compose, nginx and systemd files match the old release, then
# deploy.sh runs with the previous tag without overwriting .previous_tag.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

KASUWA_DIR="${KASUWA_DIR:-/opt/kasuwa}"
ENV_FILE="${ENV_FILE:-${KASUWA_DIR}/.env}"
PREVIOUS_TAG_FILE="${PREVIOUS_TAG_FILE:-${KASUWA_DIR}/.previous_tag}"

log() { printf '%s [rollback] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

command -v git >/dev/null 2>&1 || die "git is required"

[[ -f "$PREVIOUS_TAG_FILE" ]] ||
  die "no previous tag recorded at $PREVIOUS_TAG_FILE; refusing rollback"
PREVIOUS_TAG="$(tr -d '[:space:]' <"$PREVIOUS_TAG_FILE")"
[[ "$PREVIOUS_TAG" =~ ^sha-[0-9a-f]{40}$ ]] ||
  die "invalid previous tag in $PREVIOUS_TAG_FILE: '$PREVIOUS_TAG'"
PREVIOUS_SHA="${PREVIOUS_TAG#sha-}"

git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
  die "$REPO_ROOT is not a git checkout"

if ! git -C "$REPO_ROOT" cat-file -e "${PREVIOUS_SHA}^{commit}" 2>/dev/null; then
  log "fetching commit $PREVIOUS_SHA from origin"
  git -C "$REPO_ROOT" fetch --no-tags origin "$PREVIOUS_SHA" ||
    die "could not fetch commit $PREVIOUS_SHA"
fi

log "checking out previous release $PREVIOUS_TAG ($PREVIOUS_SHA)"
git -C "$REPO_ROOT" checkout --detach "$PREVIOUS_SHA" ||
  die "could not check out commit $PREVIOUS_SHA"

# Preserve .previous_tag even if an older deploy.sh in the checked-out release
# predates KASUWA_SKIP_PREVIOUS_TAG.
SAVED_PREVIOUS_TAG="$(mktemp)" || die "cannot create temp file for .previous_tag"
cp -p "$PREVIOUS_TAG_FILE" "$SAVED_PREVIOUS_TAG" ||
  { rm -f "$SAVED_PREVIOUS_TAG"; die "cannot back up $PREVIOUS_TAG_FILE"; }
restore_previous_tag() {
  if [[ -n "${SAVED_PREVIOUS_TAG:-}" && -f "$SAVED_PREVIOUS_TAG" ]]; then
    cp -p "$SAVED_PREVIOUS_TAG" "$PREVIOUS_TAG_FILE" || true
    rm -f "$SAVED_PREVIOUS_TAG" || true
  fi
}
trap restore_previous_tag EXIT

log "running deploy.sh for $PREVIOUS_TAG"
KASUWA_SKIP_PREVIOUS_TAG=1 \
  KASUWA_DIR="$KASUWA_DIR" \
  ENV_FILE="$ENV_FILE" \
  PREVIOUS_TAG_FILE="$PREVIOUS_TAG_FILE" \
  bash "${REPO_ROOT}/deploy/scripts/deploy.sh" "$PREVIOUS_TAG" ||
  die "rollback deploy failed for $PREVIOUS_TAG"

log "rollback succeeded: $PREVIOUS_TAG"
