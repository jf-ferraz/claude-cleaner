#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${PROJECT_ROOT}/claude-cleaner.sh"
source "${PROJECT_ROOT}/tests/common.sh"

WORKDIR="$(mktemp -d)"
ROOT="${WORKDIR}/.claude"
CACHE_BASE="${WORKDIR}/cache"
CONFIG_FILE="${WORKDIR}/config.json"
STATE_FILE="${WORKDIR}/state.json"

cleanup() {
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

mkdir -p \
  "$ROOT/projects/project-safe/memory" \
  "$ROOT/projects/project-safe/session-1/subagents" \
  "$ROOT/debug" \
  "$ROOT/file-history" \
  "$ROOT/session-env"

make_file "$ROOT/projects/project-safe/memory/MEMORY.md" "safe memory"
make_file "$ROOT/projects/project-safe/session-1.jsonl" "old session"
make_file "$ROOT/projects/project-safe/session-1/subagents/log.txt" "subagent"
make_file "$ROOT/debug/session-1.txt" "debug"
make_file "$ROOT/file-history/session-1/history.txt" "history"
make_file "$ROOT/session-env/session-1/env.txt" "env"

set_age '40 days ago' \
  "$ROOT/projects/project-safe/session-1.jsonl" \
  "$ROOT/projects/project-safe/session-1" \
  "$ROOT/projects/project-safe/session-1/subagents/log.txt" \
  "$ROOT/debug/session-1.txt" \
  "$ROOT/file-history/session-1" \
  "$ROOT/file-history/session-1/history.txt" \
  "$ROOT/session-env/session-1" \
  "$ROOT/session-env/session-1/env.txt"

bash "$SCRIPT" scan \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" \
  --keep-recent-projects 0 \
  --keep-sessions-per-project 0 \
  --project-retention-days 90 \
  --session-retention-days 10 \
  --debug-retention-days 7 \
  --file-history-retention-days 10 \
  --ephemeral-retention-days 7 \
  --project-max-size-mb 1 >/dev/null

INVENTORY="$(find "$CACHE_BASE/runs" -name inventory.json | sort | tail -1)"
assert_exists "$INVENTORY"
jq -e '.config.report.top_projects_limit == 10' "$INVENTORY" >/dev/null || fail "expected inventory config snapshot to include report limit"

bash "$SCRIPT" report --inventory "$INVENTORY" --config "$CONFIG_FILE" --json >"${WORKDIR}/report.json"
jq -e '.stats.projects == 1' "${WORKDIR}/report.json" >/dev/null || fail "expected JSON report to expose stats"

bash "$SCRIPT" doctor \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" >"${WORKDIR}/doctor.txt"
assert_file_contains "${WORKDIR}/doctor.txt" "command: jq"
assert_file_contains "${WORKDIR}/doctor.txt" "config-file:"
assert_file_contains "${WORKDIR}/doctor.txt" "rescan_after_actions="

if rg -n 'gum choose .*2>/dev/null' "${PROJECT_ROOT}/lib/ui.sh" >/dev/null 2>&1; then
  fail "interactive gum menus must not suppress stderr or the TUI becomes invisible"
fi

assert_command_fails bash "$SCRIPT" pin "bad/project" --cache-base "$CACHE_BASE" --config "$CONFIG_FILE" --state-file "$STATE_FILE"

EVIL_TARGET="${WORKDIR}/outside.txt"
make_file "$EVIL_TARGET" "do not touch"
EVIL_INVENTORY="${WORKDIR}/evil-inventory.json"
cat >"$EVIL_INVENTORY" <<EOF
{
  "candidates": [
    {
      "id": "candidate:evil",
      "recommended": true,
      "paths": ["$EVIL_TARGET"]
    }
  ]
}
EOF

assert_command_fails bash "$SCRIPT" apply --recommended \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" \
  --inventory "$EVIL_INVENTORY"
assert_exists "$EVIL_TARGET"

EVIL_RUN="evil-run"
EVIL_ARCHIVE_DIR="${CACHE_BASE}/archives/${EVIL_RUN}"
mkdir -p "${EVIL_ARCHIVE_DIR}/files"
make_file "${EVIL_ARCHIVE_DIR}/files/payload.txt" "restore me"
cat >"${EVIL_ARCHIVE_DIR}/manifest.json" <<EOF
{
  "run_id": "${EVIL_RUN}",
  "action": "archive",
  "selection_kind": "candidate",
  "label": "evil",
  "created_at": "2026-03-21T00:00:00-03:00",
  "archive_dir": "${EVIL_ARCHIVE_DIR}",
  "total_bytes": 10,
  "entry_count": 1,
  "entries": [
    {
      "original_path": "${WORKDIR}/outside-restore.txt",
      "archive_path": "${EVIL_ARCHIVE_DIR}/files/payload.txt",
      "size_bytes": 10
    }
  ]
}
EOF

assert_command_fails bash "$SCRIPT" undo "$EVIL_RUN" \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE"
assert_exists "${EVIL_ARCHIVE_DIR}/files/payload.txt"
assert_missing "${WORKDIR}/outside-restore.txt"

printf 'hardening test passed\n'
