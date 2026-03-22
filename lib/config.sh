config_bool_json() {
  if [[ "${1:-0}" -eq 1 ]]; then
    printf 'true\n'
  else
    printf 'false\n'
  fi
}

active_config_json() {
  local show_report_json
  local rescan_after_actions_json
  show_report_json="$(config_bool_json "$INTERACTIVE_SHOW_REPORT_ON_START")"
  rescan_after_actions_json="$(config_bool_json "$INTERACTIVE_RESCAN_AFTER_ACTIONS")"

  jq -nc \
    --argjson schema_version 1 \
    --arg generated_at "$(date --iso-8601=seconds)" \
    --arg config_file "$CONFIG_FILE" \
    --arg root "$ROOT" \
    --arg cache_base "$CACHE_BASE" \
    --arg state_file "$STATE_FILE" \
    --argjson keep_recent_projects "$KEEP_RECENT_PROJECTS" \
    --argjson keep_sessions_per_project "$KEEP_SESSIONS_PER_PROJECT" \
    --argjson project_retention_days "$PROJECT_RETENTION_DAYS" \
    --argjson session_retention_days "$SESSION_RETENTION_DAYS" \
    --argjson debug_retention_days "$DEBUG_RETENTION_DAYS" \
    --argjson file_history_retention_days "$FILE_HISTORY_RETENTION_DAYS" \
    --argjson ephemeral_retention_days "$EPHEMERAL_RETENTION_DAYS" \
    --argjson session_env_retention_days "$SESSION_ENV_RETENTION_DAYS" \
    --argjson project_max_size_mb "$PROJECT_MAX_SIZE_MB" \
    --argjson project_min_size_mb "$PROJECT_MIN_SIZE_MB" \
    --argjson session_min_size_mb "$SESSION_MIN_SIZE_MB" \
    --argjson artifact_min_size_kb "$ARTIFACT_MIN_SIZE_KB" \
    --argjson size_prune_grace_days "$SIZE_PRUNE_GRACE_DAYS" \
    --argjson show_report_on_start "$show_report_json" \
    --argjson rescan_after_actions "$rescan_after_actions_json" \
    --argjson project_preview_top_sessions "$PROJECT_PREVIEW_TOP_SESSIONS" \
    --argjson archive_preview_entries "$ARCHIVE_PREVIEW_ENTRIES" \
    --argjson report_top_projects_limit "$REPORT_TOP_PROJECTS_LIMIT" \
    '{
      schema_version: $schema_version,
      generated_at: $generated_at,
      paths: {
        config_file: $config_file,
        root: $root,
        cache_base: $cache_base,
        state_file: $state_file
      },
      policy: {
        keep_recent_projects: $keep_recent_projects,
        keep_sessions_per_project: $keep_sessions_per_project,
        project_retention_days: $project_retention_days,
        session_retention_days: $session_retention_days,
        debug_retention_days: $debug_retention_days,
        file_history_retention_days: $file_history_retention_days,
        ephemeral_retention_days: $ephemeral_retention_days,
        session_env_retention_days: $session_env_retention_days,
        project_max_size_mb: $project_max_size_mb,
        project_min_size_mb: $project_min_size_mb,
        session_min_size_mb: $session_min_size_mb,
        artifact_min_size_kb: $artifact_min_size_kb,
        size_prune_grace_days: $size_prune_grace_days
      },
      interactive: {
        show_report_on_start: $show_report_on_start,
        rescan_after_actions: $rescan_after_actions,
        project_preview_top_sessions: $project_preview_top_sessions,
        archive_preview_entries: $archive_preview_entries
      },
      report: {
        top_projects_limit: $report_top_projects_limit
      }
    }'
}

write_config_file() {
  local path="$1"
  ensure_dir "$(dirname -- "$path")"
  active_config_json | jq '.' >"$path"
}

ensure_config_file() {
  [[ "$USE_CONFIG" -eq 1 ]] || return 0
  ensure_dir "$(dirname -- "$CONFIG_FILE")"
  if [[ ! -f "$CONFIG_FILE" ]]; then
    write_config_file "$CONFIG_FILE"
  fi
}

config_assign_path() {
  local jq_path="$1" var_name="$2"
  local value=""
  value="$(jq -r "${jq_path} // empty" "$CONFIG_FILE")"
  [[ -n "$value" ]] || return 0
  printf -v "$var_name" '%s' "$(resolve_user_path "$value")"
}

config_assign_positive_int() {
  local jq_path="$1" var_name="$2" label="$3"
  local value=""
  value="$(jq -r "${jq_path} // empty" "$CONFIG_FILE")"
  [[ -n "$value" ]] || return 0
  require_positive_int "$label" "$value"
  printf -v "$var_name" '%s' "$value"
}

config_assign_bool() {
  local jq_path="$1" var_name="$2" label="$3"
  local value=""
  value="$(jq -r "${jq_path} // empty" "$CONFIG_FILE")"
  case "$value" in
    "") return 0 ;;
    true) printf -v "$var_name" '%s' 1 ;;
    false) printf -v "$var_name" '%s' 0 ;;
    *) die "$label in config must be true or false" ;;
  esac
}

load_config_file() {
  [[ "$USE_CONFIG" -eq 1 ]] || return 0
  [[ -f "$CONFIG_FILE" ]] || return 0

  jq -e 'type == "object"' "$CONFIG_FILE" >/dev/null 2>&1 || die "Config file must be a JSON object: $CONFIG_FILE"

  config_assign_path '.paths.root' ROOT
  config_assign_path '.paths.cache_base' CACHE_BASE
  RUNS_BASE="${CACHE_BASE}/runs"
  ARCHIVE_BASE="${CACHE_BASE}/archives"
  config_assign_path '.paths.state_file' STATE_FILE

  config_assign_positive_int '.policy.keep_recent_projects' KEEP_RECENT_PROJECTS "policy.keep_recent_projects"
  config_assign_positive_int '.policy.keep_sessions_per_project' KEEP_SESSIONS_PER_PROJECT "policy.keep_sessions_per_project"
  config_assign_positive_int '.policy.project_retention_days' PROJECT_RETENTION_DAYS "policy.project_retention_days"
  config_assign_positive_int '.policy.session_retention_days' SESSION_RETENTION_DAYS "policy.session_retention_days"
  config_assign_positive_int '.policy.debug_retention_days' DEBUG_RETENTION_DAYS "policy.debug_retention_days"
  config_assign_positive_int '.policy.file_history_retention_days' FILE_HISTORY_RETENTION_DAYS "policy.file_history_retention_days"
  config_assign_positive_int '.policy.ephemeral_retention_days' EPHEMERAL_RETENTION_DAYS "policy.ephemeral_retention_days"
  config_assign_positive_int '.policy.session_env_retention_days' SESSION_ENV_RETENTION_DAYS "policy.session_env_retention_days"
  config_assign_positive_int '.policy.project_max_size_mb' PROJECT_MAX_SIZE_MB "policy.project_max_size_mb"
  config_assign_positive_int '.policy.project_min_size_mb' PROJECT_MIN_SIZE_MB "policy.project_min_size_mb"
  config_assign_positive_int '.policy.session_min_size_mb' SESSION_MIN_SIZE_MB "policy.session_min_size_mb"
  config_assign_positive_int '.policy.artifact_min_size_kb' ARTIFACT_MIN_SIZE_KB "policy.artifact_min_size_kb"
  config_assign_positive_int '.policy.size_prune_grace_days' SIZE_PRUNE_GRACE_DAYS "policy.size_prune_grace_days"

  config_assign_bool '.interactive.show_report_on_start' INTERACTIVE_SHOW_REPORT_ON_START "interactive.show_report_on_start"
  config_assign_bool '.interactive.rescan_after_actions' INTERACTIVE_RESCAN_AFTER_ACTIONS "interactive.rescan_after_actions"
  config_assign_positive_int '.interactive.project_preview_top_sessions' PROJECT_PREVIEW_TOP_SESSIONS "interactive.project_preview_top_sessions"
  config_assign_positive_int '.interactive.archive_preview_entries' ARCHIVE_PREVIEW_ENTRIES "interactive.archive_preview_entries"
  config_assign_positive_int '.report.top_projects_limit' REPORT_TOP_PROJECTS_LIMIT "report.top_projects_limit"
}

bootstrap_config_args() {
  BOOTSTRAP_ARGS=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --config)
        CONFIG_FILE="$(resolve_user_path "${2:?missing path}")"
        shift
        ;;
      --no-config)
        USE_CONFIG=0
        ;;
      *)
        BOOTSTRAP_ARGS+=("$1")
        ;;
    esac
    shift
  done
}

preview_runtime_args() {
  local args=()
  if [[ "$USE_CONFIG" -eq 1 ]]; then
    args+=("--config" "$CONFIG_FILE")
  else
    args+=("--no-config")
  fi
  args+=("--root" "$ROOT" "--cache-base" "$CACHE_BASE" "--state-file" "$STATE_FILE")
  printf '%q ' "${args[@]}"
  printf '\n'
}

run_config_wizard() {
  local extra_args=("$@")
  local script_path="${SCRIPT_DIR}/scripts/config_wizard.py"
  local base_config_tmp status
  [[ -r "$script_path" ]] || die "Missing config wizard script: $script_path"
  need_cmd python3
  base_config_tmp="$(mktemp)"
  active_config_json >"$base_config_tmp"
  if python3 "$script_path" --config-file "$CONFIG_FILE" --base-config "$base_config_tmp" "${extra_args[@]}"; then
    status=0
  else
    status=$?
  fi
  rm -f "$base_config_tmp"
  return "$status"
}

run_config_command() {
  local subcommand="${1:-show}"
  shift || true
  case "$subcommand" in
    init)
      if [[ -f "$CONFIG_FILE" && "$FORCE" -ne 1 ]]; then
        warn "Config already exists at $CONFIG_FILE. Use --force to overwrite it."
      else
        write_config_file "$CONFIG_FILE"
        ok "Config written to $CONFIG_FILE"
      fi
      ;;
    show)
      active_config_json | jq '.'
      ;;
    path)
      printf '%s\n' "$CONFIG_FILE"
      ;;
    wizard)
      run_config_wizard "$@"
      ;;
    *)
      die "Unknown config subcommand: $subcommand"
      ;;
  esac
}
