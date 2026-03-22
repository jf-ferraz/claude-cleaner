ensure_state_file() {
  ensure_dir "$(dirname -- "$STATE_FILE")"
  if [[ ! -f "$STATE_FILE" ]]; then
    printf '{"pinned_projects":[]}\n' >"$STATE_FILE"
  fi
}

load_pinned_projects() {
  ensure_state_file
  jq -r '.pinned_projects[]? // empty' "$STATE_FILE"
}

is_project_pinned() {
  local project_id="$1"
  ensure_state_file
  jq -e --arg project_id "$project_id" '.pinned_projects | index($project_id) != null' "$STATE_FILE" >/dev/null
}

pin_project_ids() {
  ensure_state_file
  local tmp
  tmp="$(mktemp)"
  jq --argjson items "$(printf '%s\n' "$@" | jq -R . | jq -s .)" \
    '.pinned_projects = ((.pinned_projects + $items) | unique | sort)' \
    "$STATE_FILE" >"$tmp"
  mv "$tmp" "$STATE_FILE"
}

unpin_project_ids() {
  ensure_state_file
  local tmp
  tmp="$(mktemp)"
  jq --argjson items "$(printf '%s\n' "$@" | jq -R . | jq -s .)" \
    '.pinned_projects = (.pinned_projects - $items)' \
    "$STATE_FILE" >"$tmp"
  mv "$tmp" "$STATE_FILE"
}

project_size_budget_bytes() {
  echo $((PROJECT_MAX_SIZE_MB * 1024 * 1024))
}

check_running_processes() {
  local procs=""
  procs="$(pgrep -fa '(^|/)(claude|claude-code)( |$)' || true)"
  if [[ -n "$procs" && "$FORCE" -ne 1 ]]; then
    err "Claude/claude-code appears to be running:"
    printf '%s\n' "$procs" >&2
    die "Close Claude Code first, or re-run with --force."
  fi
}

json_array_from_file() {
  local file="$1"
  if [[ ! -s "$file" ]]; then
    echo '[]'
    return 0
  fi
  jq -s . "$file"
}

sanitize_run_id() {
  date +%Y%m%d-%H%M%S-%N
}

new_run_id() {
  printf '%s-%s\n' "$(sanitize_run_id)" "$$"
}

scan_output_paths() {
  local run_id="$1"
  local run_dir="${RUNS_BASE}/${run_id}"
  ensure_dir "$run_dir"
  printf '%s\n' "$run_dir"
}

latest_inventory_path() {
  find "$RUNS_BASE" -mindepth 2 -maxdepth 2 -type f -name inventory.json 2>/dev/null | sort | tail -1
}

resolve_inventory() {
  if [[ -n "$INVENTORY_PATH" ]]; then
    [[ -f "$INVENTORY_PATH" ]] || die "Inventory not found: $INVENTORY_PATH"
    printf '%s\n' "$INVENTORY_PATH"
    return 0
  fi
  if [[ "$1" == "scan" ]]; then
    scan_inventory
  else
    local latest
    latest="$(latest_inventory_path)"
    if [[ -n "$latest" && -f "$latest" ]]; then
      printf '%s\n' "$latest"
    else
      scan_inventory
    fi
  fi
}
