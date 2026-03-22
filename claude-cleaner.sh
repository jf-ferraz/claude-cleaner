#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_PATH="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/$(basename -- "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_NAME="$(basename -- "$0")"

ROOT="${HOME}/.claude"
CACHE_BASE="${HOME}/.cache/claude-cleaner"
RUNS_BASE="${CACHE_BASE}/runs"
ARCHIVE_BASE="${CACHE_BASE}/archives"
CONFIG_FILE="${HOME}/.config/claude-cleaner/config.json"
STATE_FILE="${HOME}/.config/claude-cleaner/state.json"
INVENTORY_PATH=""
VERBOSE=0
FORCE=0
ACTION_MODE="archive"
RECOMMENDED_ONLY=0
PARSED_ARGS=()
BOOTSTRAP_ARGS=()
USE_CONFIG=1

KEEP_RECENT_PROJECTS=8
KEEP_SESSIONS_PER_PROJECT=4
PROJECT_RETENTION_DAYS=45
SESSION_RETENTION_DAYS=21
DEBUG_RETENTION_DAYS=14
FILE_HISTORY_RETENTION_DAYS=21
EPHEMERAL_RETENTION_DAYS=14
SESSION_ENV_RETENTION_DAYS=21
PROJECT_MAX_SIZE_MB=512
PROJECT_MIN_SIZE_MB=0
SESSION_MIN_SIZE_MB=0
ARTIFACT_MIN_SIZE_KB=0
SIZE_PRUNE_GRACE_DAYS=7
INTERACTIVE_SHOW_REPORT_ON_START=1
INTERACTIVE_RESCAN_AFTER_ACTIONS=1
PROJECT_PREVIEW_TOP_SESSIONS=8
ARCHIVE_PREVIEW_ENTRIES=12
REPORT_TOP_PROJECTS_LIMIT=10
INTERACTIVE_UI_MODE="auto"

RED="$(printf '\033[31m')"
YEL="$(printf '\033[33m')"
GRN="$(printf '\033[32m')"
BLU="$(printf '\033[34m')"
DIM="$(printf '\033[2m')"
RST="$(printf '\033[0m')"

for module in \
  "$SCRIPT_DIR/lib/common.sh" \
  "$SCRIPT_DIR/lib/config.sh" \
  "$SCRIPT_DIR/lib/state.sh" \
  "$SCRIPT_DIR/lib/hardening.sh" \
  "$SCRIPT_DIR/lib/scan.sh" \
  "$SCRIPT_DIR/lib/report.sh" \
  "$SCRIPT_DIR/lib/execute.sh" \
  "$SCRIPT_DIR/lib/ui.sh" \
  "$SCRIPT_DIR/lib/cli.sh"; do
  [[ -r "$module" ]] || {
    printf '[err ] Missing module: %s\n' "$module" >&2
    exit 1
  }
  # shellcheck source=/dev/null
  source "$module"
done

trap release_lock EXIT

main "$@"
