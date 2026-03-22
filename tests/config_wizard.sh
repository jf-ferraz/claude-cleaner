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

mkdir -p "$ROOT"

cat <<'EOF' | bash "$SCRIPT" config wizard \
  --plain \
  --config "$CONFIG_FILE" \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --state-file "$STATE_FILE" >"${WORKDIR}/wizard.out" 2>"${WORKDIR}/wizard.log"



9
5
60
30
10
15
7
18
768
10
2
32
5
n
n
6
8
4
y
EOF

assert_exists "$CONFIG_FILE"
assert_file_contains "${WORKDIR}/wizard.log" "Config written to ${CONFIG_FILE}"
jq -e '.paths.root == "'"$ROOT"'"' "$CONFIG_FILE" >/dev/null || fail "expected wizard to keep root path"
jq -e '.policy.keep_recent_projects == 9' "$CONFIG_FILE" >/dev/null || fail "expected keep_recent_projects from wizard"
jq -e '.policy.keep_sessions_per_project == 5' "$CONFIG_FILE" >/dev/null || fail "expected keep_sessions_per_project from wizard"
jq -e '.policy.project_retention_days == 60' "$CONFIG_FILE" >/dev/null || fail "expected project_retention_days from wizard"
jq -e '.policy.session_env_retention_days == 18' "$CONFIG_FILE" >/dev/null || fail "expected session_env_retention_days from wizard"
jq -e '.policy.project_max_size_mb == 768' "$CONFIG_FILE" >/dev/null || fail "expected project_max_size_mb from wizard"
jq -e '.policy.project_min_size_mb == 10' "$CONFIG_FILE" >/dev/null || fail "expected project_min_size_mb from wizard"
jq -e '.policy.session_min_size_mb == 2' "$CONFIG_FILE" >/dev/null || fail "expected session_min_size_mb from wizard"
jq -e '.policy.artifact_min_size_kb == 32' "$CONFIG_FILE" >/dev/null || fail "expected artifact_min_size_kb from wizard"
jq -e '.policy.size_prune_grace_days == 5' "$CONFIG_FILE" >/dev/null || fail "expected size_prune_grace_days from wizard"
jq -e '.interactive.show_report_on_start == false' "$CONFIG_FILE" >/dev/null || fail "expected show_report_on_start from wizard"
jq -e '.interactive.rescan_after_actions == false' "$CONFIG_FILE" >/dev/null || fail "expected rescan_after_actions from wizard"
jq -e '.interactive.project_preview_top_sessions == 6' "$CONFIG_FILE" >/dev/null || fail "expected project_preview_top_sessions from wizard"
jq -e '.interactive.archive_preview_entries == 8' "$CONFIG_FILE" >/dev/null || fail "expected archive_preview_entries from wizard"
jq -e '.report.top_projects_limit == 4' "$CONFIG_FILE" >/dev/null || fail "expected report.top_projects_limit from wizard"

printf 'config wizard test passed\n'
