usage() {
  cat <<'EOF'
Usage:
  claude-cleaner.sh [global options] <command> [command options]

Commands:
  scan                         Scan Claude state and write a JSON inventory
  interactive                  Open the interactive project/session manager
  apply --recommended          Archive or delete recommended cleanup candidates
  config [show|init|path|wizard]
                               Show, write, or edit the persisted JSON config
  report                       Print a summary from an inventory file
  doctor                       Validate dependencies, paths, and runtime readiness
  undo RUN_ID                  Restore an archived cleanup run
  pin PROJECT_ID [...]         Pin one or more project ids
  unpin PROJECT_ID [...]       Unpin one or more project ids

Global Options:
  --root PATH                  Claude root directory (default: ~/.claude)
  --cache-base PATH            Cache base directory (default: ~/.cache/claude-cleaner)
  --config PATH                JSON config file (default: ~/.config/claude-cleaner/config.json)
  --no-config                  Ignore the persisted config file for this run
  --state-file PATH            State file (default: ~/.config/claude-cleaner/state.json)
  --inventory PATH             Reuse an existing inventory instead of scanning
  --force                      Enable destructive actions and ignore some safety guards
  --verbose                    More logs
  -h, --help                   Show this help

Policy Options:
  --keep-recent-projects N     Protect N most recent projects from whole-project archive
  --keep-sessions-per-project N
                               Keep N most recent sessions in active projects
  --project-retention-days N   Whole-project archive threshold (default: 45)
  --session-retention-days N   Session bundle archive threshold (default: 21)
  --debug-retention-days N     Orphan debug log threshold (default: 14)
  --file-history-retention-days N
                               Orphan file-history threshold (default: 21)
  --ephemeral-retention-days N Ephemeral cache threshold (default: 14)
  --session-env-retention-days N
                               Orphan session-env threshold (default: 21)
  --project-max-size-mb N      Trigger session pruning once project exceeds N MB
  --project-min-size-mb N      Skip whole-project recommendations below N MB
  --session-min-size-mb N      Skip session recommendations below N MB
  --artifact-min-size-kb N     Skip artifact recommendations below N KiB
  --size-prune-grace-days N    Minimum age for size-budget session pruning

Interactive Options:
  interactive                  Open the Python curses TUI by default
  interactive --legacy         Use the older fzf/gum interactive flow
  interactive --tui            Force the Python curses TUI and disable fallback
  --show-report-on-start       Print the scan summary before opening the menu
  --hide-report-on-start       Skip the initial scan summary in interactive mode
  --rescan-after-actions       Refresh inventory after interactive changes
  --no-rescan-after-actions    Keep the current inventory after interactive changes
  --project-preview-top-sessions N
                               Number of sessions shown in project previews
  --archive-preview-entries N  Number of archived entries shown in archive previews
  --force                      Required for delete actions inside the TUI (`x`)

Apply Options:
  --action archive|delete      Execution mode for apply (default: archive)
  --force                      Required with `--action delete`

Report Options:
  --top-projects-limit N       Number of projects shown in the text report
  --json                      Print the inventory as JSON

TUI Keys:
  move                         arrow keys or h/j/k/l
  mark                         Space or Enter
  archive                      a
  delete                       x, only when interactive was launched with --force
  pin/unpin                    p, only in Projects
  restore                      u, only in Archives
  rescan                       r
  config wizard                g
  jump                         /
  quit                         q

TUI Badges:
  Projects/Sessions            KEEP kept by policy, REC recommended cleanup, PIN pinned
  Recommended                  PROJ whole project, SESS session bundle, ART artifact
  Archives                     ARCHIVE archive run, DELETE destructive run, RESTORE undo

Examples:
  bash claude-cleaner.sh scan
  bash claude-cleaner.sh interactive
  bash claude-cleaner.sh interactive --force
  bash claude-cleaner.sh interactive --legacy
  bash claude-cleaner.sh apply --recommended
  bash claude-cleaner.sh config show
  bash claude-cleaner.sh config init --force
  bash claude-cleaner.sh config wizard
  bash claude-cleaner.sh config wizard --plain
  bash claude-cleaner.sh report --json
  bash claude-cleaner.sh doctor
  bash claude-cleaner.sh apply --recommended --action delete --force
  bash claude-cleaner.sh undo 20260321-220000-12345
EOF
}

internal_preview_dispatch() {
  case "${1:-}" in
    __project-preview)
      shift
      local inventory_json="${INVENTORY_PATH:-}" project_id=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --inventory) inventory_json="$2"; shift ;;
          --project-id) project_id="$2"; shift ;;
        esac
        shift
      done
      preview_project "$inventory_json" "$project_id"
      ;;
    __session-preview)
      shift
      local inventory_json="${INVENTORY_PATH:-}" pair=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --inventory) inventory_json="$2"; shift ;;
          --pair) pair="$2"; shift ;;
        esac
        shift
      done
      preview_session "$inventory_json" "${pair%%/*}" "${pair#*/}"
      ;;
    __candidate-preview)
      shift
      local inventory_json="${INVENTORY_PATH:-}" candidate_id=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --inventory) inventory_json="$2"; shift ;;
          --candidate-id) candidate_id="$2"; shift ;;
        esac
        shift
      done
      preview_candidate "$inventory_json" "$candidate_id"
      ;;
    __archive-preview)
      shift
      local run_id=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --run-id) run_id="$2"; shift ;;
        esac
        shift
      done
      preview_archive "$run_id"
      ;;
    *)
      return 1
      ;;
  esac
}

parse_global_args() {
  PARSED_ARGS=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --root)
        ROOT="$(resolve_user_path "${2:?missing path}")"
        shift
        ;;
      --cache-base)
        CACHE_BASE="$(resolve_user_path "${2:?missing path}")"
        RUNS_BASE="${CACHE_BASE}/runs"
        ARCHIVE_BASE="${CACHE_BASE}/archives"
        shift
        ;;
      --state-file)
        STATE_FILE="$(resolve_user_path "${2:?missing path}")"
        shift
        ;;
      --inventory)
        INVENTORY_PATH="$(resolve_user_path "${2:?missing path}")"
        shift
        ;;
      --keep-recent-projects)
        KEEP_RECENT_PROJECTS="${2:?missing value}"
        require_positive_int "--keep-recent-projects" "$KEEP_RECENT_PROJECTS"
        shift
        ;;
      --keep-sessions-per-project)
        KEEP_SESSIONS_PER_PROJECT="${2:?missing value}"
        require_positive_int "--keep-sessions-per-project" "$KEEP_SESSIONS_PER_PROJECT"
        shift
        ;;
      --project-retention-days)
        PROJECT_RETENTION_DAYS="${2:?missing value}"
        require_positive_int "--project-retention-days" "$PROJECT_RETENTION_DAYS"
        shift
        ;;
      --session-retention-days)
        SESSION_RETENTION_DAYS="${2:?missing value}"
        require_positive_int "--session-retention-days" "$SESSION_RETENTION_DAYS"
        shift
        ;;
      --debug-retention-days)
        DEBUG_RETENTION_DAYS="${2:?missing value}"
        require_positive_int "--debug-retention-days" "$DEBUG_RETENTION_DAYS"
        shift
        ;;
      --file-history-retention-days)
        FILE_HISTORY_RETENTION_DAYS="${2:?missing value}"
        require_positive_int "--file-history-retention-days" "$FILE_HISTORY_RETENTION_DAYS"
        shift
        ;;
      --ephemeral-retention-days)
        EPHEMERAL_RETENTION_DAYS="${2:?missing value}"
        require_positive_int "--ephemeral-retention-days" "$EPHEMERAL_RETENTION_DAYS"
        shift
        ;;
      --session-env-retention-days)
        SESSION_ENV_RETENTION_DAYS="${2:?missing value}"
        require_positive_int "--session-env-retention-days" "$SESSION_ENV_RETENTION_DAYS"
        shift
        ;;
      --project-max-size-mb)
        PROJECT_MAX_SIZE_MB="${2:?missing value}"
        require_positive_int "--project-max-size-mb" "$PROJECT_MAX_SIZE_MB"
        shift
        ;;
      --project-min-size-mb)
        PROJECT_MIN_SIZE_MB="${2:?missing value}"
        require_positive_int "--project-min-size-mb" "$PROJECT_MIN_SIZE_MB"
        shift
        ;;
      --session-min-size-mb)
        SESSION_MIN_SIZE_MB="${2:?missing value}"
        require_positive_int "--session-min-size-mb" "$SESSION_MIN_SIZE_MB"
        shift
        ;;
      --artifact-min-size-kb)
        ARTIFACT_MIN_SIZE_KB="${2:?missing value}"
        require_positive_int "--artifact-min-size-kb" "$ARTIFACT_MIN_SIZE_KB"
        shift
        ;;
      --size-prune-grace-days)
        SIZE_PRUNE_GRACE_DAYS="${2:?missing value}"
        require_positive_int "--size-prune-grace-days" "$SIZE_PRUNE_GRACE_DAYS"
        shift
        ;;
      --show-report-on-start)
        INTERACTIVE_SHOW_REPORT_ON_START=1
        ;;
      --hide-report-on-start)
        INTERACTIVE_SHOW_REPORT_ON_START=0
        ;;
      --rescan-after-actions)
        INTERACTIVE_RESCAN_AFTER_ACTIONS=1
        ;;
      --no-rescan-after-actions)
        INTERACTIVE_RESCAN_AFTER_ACTIONS=0
        ;;
      --project-preview-top-sessions)
        PROJECT_PREVIEW_TOP_SESSIONS="${2:?missing value}"
        require_positive_int "--project-preview-top-sessions" "$PROJECT_PREVIEW_TOP_SESSIONS"
        shift
        ;;
      --archive-preview-entries)
        ARCHIVE_PREVIEW_ENTRIES="${2:?missing value}"
        require_positive_int "--archive-preview-entries" "$ARCHIVE_PREVIEW_ENTRIES"
        shift
        ;;
      --top-projects-limit)
        REPORT_TOP_PROJECTS_LIMIT="${2:?missing value}"
        require_positive_int "--top-projects-limit" "$REPORT_TOP_PROJECTS_LIMIT"
        shift
        ;;
      --force)
        FORCE=1
        ;;
      --verbose)
        VERBOSE=1
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        PARSED_ARGS+=("$1")
        ;;
    esac
    shift
  done
}

main() {
  bootstrap_config_args "$@"
  set -- "${BOOTSTRAP_ARGS[@]}"
  if [[ "$USE_CONFIG" -eq 1 ]]; then
    load_config_file
  fi

  parse_global_args "$@"
  set -- "${PARSED_ARGS[@]}"

  if internal_preview_dispatch "$@"; then
    exit 0
  fi

  need_cmd find
  need_cmd jq
  need_cmd awk
  need_cmd sort
  need_cmd du
  need_cmd stat
  need_cmd pgrep
  need_cmd numfmt
  need_cmd realpath

  local command="${1:-interactive}"
  [[ $# -gt 0 ]] && shift || true
  acquire_lock "$command"

  case "$command" in
    scan|interactive|apply|undo|pin|unpin|doctor|__scan-path|__project-action|__session-action|__candidate-action)
      ensure_dir "$RUNS_BASE"
      ensure_dir "$ARCHIVE_BASE"
      ensure_state_file
      ;;
  esac

  case "$command" in
    scan|interactive|apply|__scan-path|__project-action|__session-action|__candidate-action)
      [[ -d "$ROOT" ]] || die "Claude root not found: $ROOT"
      ;;
  esac

  case "$command" in
    scan)
      INVENTORY_PATH="$(scan_inventory)"
      ok "Inventory written to $INVENTORY_PATH"
      print_report "$INVENTORY_PATH"
      ;;
    interactive)
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --legacy) INTERACTIVE_UI_MODE="legacy" ;;
          --tui) INTERACTIVE_UI_MODE="tui" ;;
          *) die "Unknown interactive option: $1" ;;
        esac
        shift
      done
      INVENTORY_PATH="$(resolve_inventory interactive)"
      if [[ "$INTERACTIVE_UI_MODE" == "legacy" ]]; then
        need_cmd fzf
        if [[ "$INTERACTIVE_SHOW_REPORT_ON_START" -eq 1 ]]; then
          print_report "$INVENTORY_PATH"
        fi
        interactive_main "$INVENTORY_PATH"
      else
        release_lock
        if run_interactive_tui "$INVENTORY_PATH" "$([[ "$INTERACTIVE_UI_MODE" == "tui" ]] && printf '1' || printf '0')"; then
          :
        elif [[ "$INTERACTIVE_UI_MODE" == "auto" ]]; then
          acquire_lock "interactive"
          need_cmd fzf
          if [[ "$INTERACTIVE_SHOW_REPORT_ON_START" -eq 1 ]]; then
            print_report "$INVENTORY_PATH"
          fi
          interactive_main "$INVENTORY_PATH"
        else
          exit 1
        fi
      fi
      ;;
    config)
      run_config_command "${1:-show}" "${@:2}"
      ;;
    apply)
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --recommended) RECOMMENDED_ONLY=1 ;;
          --action)
            ACTION_MODE="${2:?missing action}"
            shift
            ;;
          *) die "Unknown apply option: $1" ;;
        esac
        shift
      done
      [[ "$RECOMMENDED_ONLY" -eq 1 ]] || die "Only --recommended is currently supported for apply."
      [[ "$ACTION_MODE" == "archive" || "$ACTION_MODE" == "delete" ]] || die "--action must be archive or delete"
      INVENTORY_PATH="$(resolve_inventory apply)"
      apply_recommended "$INVENTORY_PATH"
      ;;
    report)
      local report_json=0
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --json) report_json=1 ;;
          *) die "Unknown report option: $1" ;;
        esac
        shift
      done
      INVENTORY_PATH="$(resolve_inventory report)"
      if [[ "$report_json" -eq 1 ]]; then
        jq '.' "$INVENTORY_PATH"
      else
        print_report "$INVENTORY_PATH"
      fi
      ;;
    doctor)
      if ! run_doctor; then
        exit 1
      fi
      ;;
    undo)
      [[ $# -ge 1 ]] || die "undo requires a RUN_ID"
      undo_run "$1"
      ;;
    pin)
      [[ $# -ge 1 ]] || die "pin requires at least one PROJECT_ID"
      validate_project_ids "$@"
      pin_project_ids "$@"
      ok "Pinned $*"
      ;;
    unpin)
      [[ $# -ge 1 ]] || die "unpin requires at least one PROJECT_ID"
      validate_project_ids "$@"
      unpin_project_ids "$@"
      ok "Unpinned $*"
      ;;
    __scan-path)
      INVENTORY_PATH="$(scan_inventory)"
      printf '%s\n' "$INVENTORY_PATH"
      ;;
    __project-action)
      local project_action="archive"
      local -a project_ids=()
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --action)
            project_action="${2:?missing action}"
            shift
            ;;
          *)
            project_ids+=("$1")
            ;;
        esac
        shift
      done
      [[ "$project_action" == "archive" || "$project_action" == "delete" ]] || die "--action must be archive or delete"
      ((${#project_ids[@]} > 0)) || die "__project-action requires at least one project id"
      INVENTORY_PATH="$(resolve_inventory report)"
      execute_project_selection "$INVENTORY_PATH" "$project_action" "${project_ids[@]}"
      ;;
    __session-action)
      local session_action="archive"
      local -a session_pairs=()
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --action)
            session_action="${2:?missing action}"
            shift
            ;;
          *)
            session_pairs+=("$1")
            ;;
        esac
        shift
      done
      [[ "$session_action" == "archive" || "$session_action" == "delete" ]] || die "--action must be archive or delete"
      ((${#session_pairs[@]} > 0)) || die "__session-action requires at least one session pair"
      INVENTORY_PATH="$(resolve_inventory report)"
      execute_session_selection "$INVENTORY_PATH" "$session_action" "${session_pairs[@]}"
      ;;
    __candidate-action)
      local candidate_action="archive"
      local -a candidate_ids=()
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --action)
            candidate_action="${2:?missing action}"
            shift
            ;;
          *)
            candidate_ids+=("$1")
            ;;
        esac
        shift
      done
      [[ "$candidate_action" == "archive" || "$candidate_action" == "delete" ]] || die "--action must be archive or delete"
      ((${#candidate_ids[@]} > 0)) || die "__candidate-action requires at least one candidate id"
      INVENTORY_PATH="$(resolve_inventory report)"
      execute_candidate_selection "$INVENTORY_PATH" "$candidate_action" "${candidate_ids[@]}"
      ;;
    *)
      die "Unknown command: $command"
      ;;
  esac
}
