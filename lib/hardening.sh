LOCK_HELD=0
LOCK_FD=""

validate_project_id() {
  local project_id="$1"
  [[ -n "$project_id" ]] || die "Project id must not be empty"
  [[ "$project_id" != */* ]] || die "Project id must not contain '/'"
  [[ "$project_id" != *$'\n'* ]] || die "Project id must not contain newlines"
}

validate_project_ids() {
  local project_id
  for project_id in "$@"; do
    validate_project_id "$project_id"
  done
}

path_is_within_prefix() {
  local path="$1" prefix="$2"
  [[ "$path" == "$prefix" || "$path" == "$prefix/"* ]]
}

existing_realpath_or_die() {
  local path="$1" purpose="$2"
  [[ -e "$path" ]] || die "Missing ${purpose}: $path"
  realpath_safe "$path"
}

require_managed_existing_path() {
  local path="$1" purpose="${2:-path}"
  local resolved
  resolved="$(existing_realpath_or_die "$path" "$purpose")"
  path_is_within_prefix "$resolved" "$ROOT" || die "Refusing ${purpose} outside Claude root: $resolved"
  [[ "$resolved" != "$ROOT" ]] || die "Refusing to operate on Claude root directly: $resolved"
  printf '%s\n' "$resolved"
}

require_restore_target_path() {
  local path="$1"
  path_is_within_prefix "$path" "$ROOT" || die "Refusing restore target outside Claude root: $path"
  [[ "$path" != "$ROOT" ]] || die "Refusing to restore Claude root directly"
}

require_archive_source_path() {
  local run_id="$1" archive_path="$2"
  local run_dir="${ARCHIVE_BASE}/${run_id}"
  local resolved
  resolved="$(existing_realpath_or_die "$archive_path" "archive source")"
  path_is_within_prefix "$resolved" "$run_dir" || die "Refusing archive source outside run dir: $resolved"
  printf '%s\n' "$resolved"
}

lock_file_path() {
  printf '%s\n' "${CACHE_BASE}/claude-cleaner.lock"
}

command_requires_lock() {
  case "${1:-}" in
    scan|interactive|apply|undo|pin|unpin|config|__scan-path|__project-action|__session-action|__candidate-action)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

acquire_lock() {
  local command_name="${1:-}"
  command_requires_lock "$command_name" || return 0
  ensure_dir "$CACHE_BASE"
  exec {LOCK_FD}> "$(lock_file_path)"
  if ! flock -n "$LOCK_FD"; then
    die "Another claude-cleaner process is running for this cache base."
  fi
  LOCK_HELD=1
}

release_lock() {
  if [[ "$LOCK_HELD" -eq 1 && -n "$LOCK_FD" ]]; then
    flock -u "$LOCK_FD" 2>/dev/null || true
    eval "exec ${LOCK_FD}>&-"
    LOCK_HELD=0
    LOCK_FD=""
  fi
}

doctor_status_line() {
  local level="$1" label="$2" message="$3"
  case "$level" in
    ok) ok "${label}: ${message}" ;;
    warn) warn "${label}: ${message}" ;;
    err) err "${label}: ${message}" ;;
  esac
}

run_doctor() {
  local failures=0
  local cmd

  for cmd in find jq awk sort du stat pgrep numfmt realpath flock make mktemp; do
    if command -v "$cmd" >/dev/null 2>&1; then
      doctor_status_line ok "command" "$cmd"
    else
      if [[ "$cmd" == "make" ]]; then
        doctor_status_line warn "optional" "$cmd not found"
      else
        doctor_status_line err "command" "$cmd not found"
        failures=$((failures + 1))
      fi
    fi
  done

  for cmd in gum fzf whiptail; do
    if command -v "$cmd" >/dev/null 2>&1; then
      doctor_status_line ok "interactive" "$cmd"
    else
      doctor_status_line warn "interactive" "$cmd not found"
    fi
  done

  if command -v python3 >/dev/null 2>&1; then
    doctor_status_line ok "wizard" "python3"
  else
    doctor_status_line warn "wizard" "python3 not found"
  fi

  if [[ -d "$ROOT" ]]; then
    doctor_status_line ok "root" "$ROOT"
  else
    doctor_status_line err "root" "missing: $ROOT"
    failures=$((failures + 1))
  fi

  ensure_dir "$RUNS_BASE"
  ensure_dir "$ARCHIVE_BASE"
  ensure_state_file

  [[ -w "$CACHE_BASE" ]] && doctor_status_line ok "cache" "$CACHE_BASE writable" || {
    doctor_status_line err "cache" "$CACHE_BASE is not writable"
    failures=$((failures + 1))
  }

  [[ -w "$(dirname -- "$STATE_FILE")" ]] && doctor_status_line ok "state" "$STATE_FILE directory writable" || {
    doctor_status_line err "state" "$STATE_FILE directory is not writable"
    failures=$((failures + 1))
  }

  if [[ "$USE_CONFIG" -eq 1 ]]; then
    doctor_status_line ok "config-file" "$CONFIG_FILE"
  else
    doctor_status_line warn "config-file" "disabled for this run"
  fi

  doctor_status_line ok "policy" "keep_recent_projects=$KEEP_RECENT_PROJECTS keep_sessions_per_project=$KEEP_SESSIONS_PER_PROJECT project_retention_days=$PROJECT_RETENTION_DAYS session_retention_days=$SESSION_RETENTION_DAYS session_env_retention_days=$SESSION_ENV_RETENTION_DAYS"
  doctor_status_line ok "policy" "debug_retention_days=$DEBUG_RETENTION_DAYS file_history_retention_days=$FILE_HISTORY_RETENTION_DAYS ephemeral_retention_days=$EPHEMERAL_RETENTION_DAYS project_max_size_mb=$PROJECT_MAX_SIZE_MB project_min_size_mb=$PROJECT_MIN_SIZE_MB session_min_size_mb=$SESSION_MIN_SIZE_MB artifact_min_size_kb=$ARTIFACT_MIN_SIZE_KB size_prune_grace_days=$SIZE_PRUNE_GRACE_DAYS"
  doctor_status_line ok "ui" "show_report_on_start=$INTERACTIVE_SHOW_REPORT_ON_START rescan_after_actions=$INTERACTIVE_RESCAN_AFTER_ACTIONS project_preview_top_sessions=$PROJECT_PREVIEW_TOP_SESSIONS archive_preview_entries=$ARCHIVE_PREVIEW_ENTRIES report_top_projects_limit=$REPORT_TOP_PROJECTS_LIMIT"

  return "$failures"
}
