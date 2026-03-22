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
  "$ROOT/projects/project-active/memory" \
  "$ROOT/projects/project-active/old-session/subagents" \
  "$ROOT/projects/project-active/old-session/tool-results" \
  "$ROOT/projects/project-active/recent-session/subagents" \
  "$ROOT/debug" \
  "$ROOT/file-history" \
  "$ROOT/session-env" \
  "$ROOT/plugins/cache"

mkdir -p \
  "$ROOT/projects/project-stale/memory" \
  "$ROOT/projects/project-stale/stale-session/subagents"

make_file "$ROOT/projects/project-active/memory/MEMORY.md" "keep me"
make_file "$ROOT/projects/project-active/recent-session.jsonl" '{"type":"user","sessionId":"recent-session","cwd":"/tmp/workspaces/project-active-app"}'
make_file "$ROOT/projects/project-active/old-session.jsonl" '{"type":"user","sessionId":"old-session","cwd":"/tmp/workspaces/project-active-app"}'
make_file "$ROOT/projects/project-active/old-session/subagents/log.txt" "subagent payload"
make_file "$ROOT/projects/project-active/old-session/tool-results/result.json" '{"ok":true}'
make_file "$ROOT/debug/old-session.txt" "debug old"
make_file "$ROOT/file-history/old-session/history.txt" "history old"
make_file "$ROOT/session-env/old-session/env.txt" "env old"
make_file "$ROOT/plugins/cache/plugin-old.bin" "plugin cache old"

make_file "$ROOT/projects/project-stale/memory/MEMORY.md" "stale project memory"
make_file "$ROOT/projects/project-stale/stale-session.jsonl" '{"type":"user","sessionId":"stale-session","cwd":"/tmp/workspaces/project-stale-docs"}'
make_file "$ROOT/projects/project-stale/stale-session/subagents/log.txt" "stale subagent"
make_file "$ROOT/debug/orphan-debug.txt" "orphan debug"

set_age '30 days ago' \
  "$ROOT/projects/project-active/old-session.jsonl" \
  "$ROOT/projects/project-active/old-session" \
  "$ROOT/projects/project-active/old-session/subagents/log.txt" \
  "$ROOT/projects/project-active/old-session/tool-results/result.json" \
  "$ROOT/debug/old-session.txt" \
  "$ROOT/file-history/old-session" \
  "$ROOT/file-history/old-session/history.txt" \
  "$ROOT/session-env/old-session" \
  "$ROOT/session-env/old-session/env.txt" \
  "$ROOT/plugins/cache/plugin-old.bin" \
  "$ROOT/projects/project-stale" \
  "$ROOT/projects/project-stale/memory/MEMORY.md" \
  "$ROOT/projects/project-stale/stale-session.jsonl" \
  "$ROOT/projects/project-stale/stale-session" \
  "$ROOT/projects/project-stale/stale-session/subagents/log.txt" \
  "$ROOT/debug/orphan-debug.txt"

set_age '1 day ago' \
  "$ROOT/projects/project-active" \
  "$ROOT/projects/project-active/memory/MEMORY.md" \
  "$ROOT/projects/project-active/recent-session.jsonl" \
  "$ROOT/projects/project-active/recent-session" \
  "$ROOT/projects/project-active/recent-session/subagents"

bash "$SCRIPT" scan \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" \
  --keep-recent-projects 0 \
  --keep-sessions-per-project 1 \
  --project-retention-days 20 \
  --session-retention-days 10 \
  --debug-retention-days 7 \
  --file-history-retention-days 10 \
  --ephemeral-retention-days 7 \
  --project-max-size-mb 1 >/dev/null

INVENTORY="$(find "$CACHE_BASE/runs" -name inventory.json | sort | tail -1)"
assert_exists "$INVENTORY"

jq -e '.stats.projects == 2' "$INVENTORY" >/dev/null || fail "expected 2 projects"
jq -e '.projects | any(.id == "project-active" and .name == "project-active-app" and .source_path == "/tmp/workspaces/project-active-app")' "$INVENTORY" >/dev/null \
  || fail "expected project display metadata from session cwd"
jq -e '.projects | any(.id == "project-active" and .workspace_group == "/tmp/workspaces")' "$INVENTORY" >/dev/null \
  || fail "expected workspace grouping metadata from session cwd"
jq -e '.candidates | any(.type == "session" and .project_id == "project-active" and .session_id == "old-session")' "$INVENTORY" >/dev/null \
  || fail "expected old active session candidate"
jq -e '.candidates | any(.type == "project" and .project_id == "project-stale")' "$INVENTORY" >/dev/null \
  || fail "expected stale project candidate"
jq -e '.candidates | any(.artifact_kind == "debug_orphan")' "$INVENTORY" >/dev/null \
  || fail "expected orphan debug candidate"

bash "$SCRIPT" pin project-stale \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" >/dev/null

bash "$SCRIPT" scan \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" \
  --keep-recent-projects 0 \
  --keep-sessions-per-project 1 \
  --project-retention-days 20 \
  --session-retention-days 10 \
  --debug-retention-days 7 \
  --file-history-retention-days 10 \
  --ephemeral-retention-days 7 \
  --project-max-size-mb 1 >/dev/null

PINNED_INVENTORY="$(find "$CACHE_BASE/runs" -name inventory.json | sort | tail -1)"
[[ "$PINNED_INVENTORY" != "$INVENTORY" ]] || fail "expected each scan to write a unique inventory path"
jq -e '.candidates | any(.type == "project" and .project_id == "project-stale") | not' "$PINNED_INVENTORY" >/dev/null \
  || fail "expected pinned stale project to be excluded"

bash "$SCRIPT" unpin project-stale \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" >/dev/null

bash "$SCRIPT" scan \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" \
  --keep-recent-projects 0 \
  --keep-sessions-per-project 1 \
  --project-retention-days 20 \
  --session-retention-days 10 \
  --debug-retention-days 7 \
  --file-history-retention-days 10 \
  --ephemeral-retention-days 7 \
  --project-max-size-mb 1 >/dev/null

INVENTORY="$(find "$CACHE_BASE/runs" -name inventory.json | sort | tail -1)"
[[ "$INVENTORY" != "$PINNED_INVENTORY" ]] || fail "expected each rescan to write a new inventory path"
jq -e '.candidates | any(.type == "project" and .project_id == "project-stale")' "$INVENTORY" >/dev/null \
  || fail "expected unpinned stale project candidate to return"

bash "$SCRIPT" apply --recommended \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" \
  --inventory "$INVENTORY" >/dev/null

assert_exists "$ROOT/projects/project-active/memory/MEMORY.md"
assert_exists "$ROOT/projects/project-active/recent-session.jsonl"
assert_missing "$ROOT/projects/project-active/old-session.jsonl"
assert_missing "$ROOT/projects/project-active/old-session"
assert_missing "$ROOT/projects/project-stale"
assert_missing "$ROOT/debug/orphan-debug.txt"

MANIFEST="$(find "$CACHE_BASE/archives" -name manifest.json | sort | tail -1)"
assert_exists "$MANIFEST"
RUN_ID="$(jq -r '.run_id' "$MANIFEST")"

bash "$SCRIPT" undo "$RUN_ID" \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --config "$CONFIG_FILE" \
  --state-file "$STATE_FILE" >/dev/null

bash "$SCRIPT" config init \
  --config "$CONFIG_FILE" \
  --root "$ROOT" \
  --cache-base "$CACHE_BASE" \
  --state-file "$STATE_FILE" \
  --force >/dev/null

assert_exists "$ROOT/projects/project-active/old-session.jsonl"
assert_exists "$ROOT/projects/project-active/old-session"
assert_exists "$ROOT/projects/project-stale"
assert_exists "$ROOT/debug/orphan-debug.txt"
assert_exists "$CONFIG_FILE"
jq -e '.paths.root == "'"$ROOT"'"' "$CONFIG_FILE" >/dev/null || fail "expected config root path"
jq -e '.interactive.show_report_on_start == true' "$CONFIG_FILE" >/dev/null || fail "expected interactive defaults in config"
jq -e '.report.top_projects_limit == 10' "$CONFIG_FILE" >/dev/null || fail "expected report limit in config"

printf 'smoke test passed\n'
