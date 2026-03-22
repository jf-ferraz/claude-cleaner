confirm_action() {
  local prompt="$1"
  if command -v gum >/dev/null 2>&1; then
    gum confirm "$prompt"
  elif command -v whiptail >/dev/null 2>&1; then
    whiptail --yesno "$prompt" 12 72
  else
    read -r -p "$prompt [y/N] " reply
    [[ "$reply" =~ ^[Yy]$ ]]
  fi
}

interactive_choose() {
  if command -v gum >/dev/null 2>&1; then
    gum choose "$@"
    return $?
  fi

  local options=("$@")
  local choice=""

  if command -v whiptail >/dev/null 2>&1; then
    local menu_items=()
    local option
    for option in "${options[@]}"; do
      menu_items+=("$option" "")
    done
    choice="$(
      whiptail --title "claude-cleaner" --menu "Choose an action" 18 72 8 "${menu_items[@]}" \
        3>&1 1>&2 2>&3
    )" || return 1
    printf '%s\n' "$choice"
    return 0
  fi

  local index=1
  local reply=""
  printf '\n'
  for option in "${options[@]}"; do
    printf '  %d) %s\n' "$index" "$option"
    index=$(( index + 1 ))
  done
  printf 'Select an option [1-%d]: ' "${#options[@]}" >&2
  read -r reply || return 1
  [[ "$reply" =~ ^[0-9]+$ ]] || return 1
  (( reply >= 1 && reply <= ${#options[@]} )) || return 1
  printf '%s\n' "${options[reply-1]}"
}

interactive_select_with_fzf() {
  local header="$1" preview_cmd="$2"
  if ! command -v fzf >/dev/null 2>&1; then
    die "fzf is required for interactive mode."
  fi
  fzf --ansi --multi --height=85% --layout=reverse --border \
    --delimiter=$'\t' \
    --with-nth=2.. \
    --cycle \
    --info=inline-right \
    --bind='ctrl-a:select-all,ctrl-d:deselect-all' \
    --prompt='select> ' \
    --header="$header" \
    --preview="$preview_cmd" \
    --preview-window='right:55%:wrap'
}

interactive_projects() {
  local inventory_json="$1" filter_recommended="${2:-0}"
  local selected_rows action
  local runtime_args
  runtime_args="$(preview_runtime_args)"
  selected_rows="$(
    CLAUDE_CLEANER_ROW_STYLE=ansi project_rows "$inventory_json" "$filter_recommended" \
      | interactive_select_with_fzf \
        $'Projects\nColumns: status project workspace total reclaim sess age\nTab mark • Enter choose • Ctrl-A all • Ctrl-D clear • Preview shows source path and candidates.' \
        "${SCRIPT_PATH} ${runtime_args} __project-preview --inventory ${inventory_json@Q} --project-id {1}"
  )" || return 0
  [[ -n "$selected_rows" ]] || return 0

  mapfile -t PROJECT_SELECTION < <(printf '%s\n' "$selected_rows" | cut -f1)
  action="$(interactive_choose "Review Sessions" "Archive Projects" "Delete Projects" "Pin Projects" "Unpin Projects" "Back" || true)"
  case "$action" in
    "Review Sessions")
      interactive_sessions "$inventory_json" "${PROJECT_SELECTION[0]}"
      ;;
    "Archive Projects")
      if confirm_action "Archive ${#PROJECT_SELECTION[@]} selected project(s)?"; then
        execute_project_selection "$inventory_json" "archive" "${PROJECT_SELECTION[@]}"
      fi
      ;;
    "Delete Projects")
      if [[ "$FORCE" -ne 1 ]]; then
        die "Project delete from interactive mode requires --force."
      fi
      if confirm_action "Permanently delete ${#PROJECT_SELECTION[@]} selected project(s)?"; then
        execute_project_selection "$inventory_json" "delete" "${PROJECT_SELECTION[@]}"
      fi
      ;;
    "Pin Projects")
      pin_project_ids "${PROJECT_SELECTION[@]}"
      ok "Pinned ${#PROJECT_SELECTION[@]} project(s)"
      ;;
    "Unpin Projects")
      unpin_project_ids "${PROJECT_SELECTION[@]}"
      ok "Unpinned ${#PROJECT_SELECTION[@]} project(s)"
      ;;
  esac
}

interactive_sessions() {
  local inventory_json="$1" project_filter="${2:-}" selected_rows action
  local runtime_args
  runtime_args="$(preview_runtime_args)"
  local header='Tab to mark session bundles. Enter to select.'
  if [[ -n "$project_filter" ]]; then
    header="Sessions for ${project_filter}. ${header}"
  fi

  selected_rows="$(
    CLAUDE_CLEANER_ROW_STYLE=ansi session_rows "$inventory_json" "$project_filter" 0 \
      | interactive_select_with_fzf \
        "${header}"$'\nColumns: status project session workspace size age\nTab mark • Enter choose • Ctrl-A all • Ctrl-D clear.' \
        "${SCRIPT_PATH} ${runtime_args} __session-preview --inventory ${inventory_json@Q} --pair {1}"
  )" || return 0
  [[ -n "$selected_rows" ]] || return 0

  mapfile -t SESSION_SELECTION < <(printf '%s\n' "$selected_rows" | cut -f1)
  action="$(interactive_choose "Archive Sessions" "Delete Sessions" "Back" || true)"
  case "$action" in
    "Archive Sessions")
      if confirm_action "Archive ${#SESSION_SELECTION[@]} selected session bundle(s)?"; then
        execute_session_selection "$inventory_json" "archive" "${SESSION_SELECTION[@]}"
      fi
      ;;
    "Delete Sessions")
      if [[ "$FORCE" -ne 1 ]]; then
        die "Session delete from interactive mode requires --force."
      fi
      if confirm_action "Permanently delete ${#SESSION_SELECTION[@]} selected session bundle(s)?"; then
        execute_session_selection "$inventory_json" "delete" "${SESSION_SELECTION[@]}"
      fi
      ;;
  esac
}

interactive_candidates() {
  local inventory_json="$1" selected_rows action
  local runtime_args
  runtime_args="$(preview_runtime_args)"
  selected_rows="$(
    CLAUDE_CLEANER_ROW_STYLE=ansi candidate_rows "$inventory_json" \
      | interactive_select_with_fzf \
        $'Recommended Cleanup\nColumns: type item workspace size age\nTab mark • Enter choose • Ctrl-A all • Ctrl-D clear • Preview shows reason and paths.' \
        "${SCRIPT_PATH} ${runtime_args} __candidate-preview --inventory ${inventory_json@Q} --candidate-id {1}"
  )" || return 0
  [[ -n "$selected_rows" ]] || return 0

  mapfile -t CANDIDATE_SELECTION < <(printf '%s\n' "$selected_rows" | cut -f1)
  action="$(interactive_choose "Archive Selected" "Delete Selected" "Back" || true)"
  case "$action" in
    "Archive Selected")
      if confirm_action "Archive ${#CANDIDATE_SELECTION[@]} selected candidate(s)?"; then
        execute_candidate_selection "$inventory_json" "archive" "${CANDIDATE_SELECTION[@]}"
      fi
      ;;
    "Delete Selected")
      if [[ "$FORCE" -ne 1 ]]; then
        die "Candidate delete from interactive mode requires --force."
      fi
      if confirm_action "Permanently delete ${#CANDIDATE_SELECTION[@]} selected candidate(s)?"; then
        execute_candidate_selection "$inventory_json" "delete" "${CANDIDATE_SELECTION[@]}"
      fi
      ;;
  esac
}

interactive_archives() {
  local selected_rows run_id
  local runtime_args
  runtime_args="$(preview_runtime_args)"
  selected_rows="$(
    archive_rows \
      | interactive_select_with_fzf \
        $'Archives\nColumns: run action selection entries total created\nEnter restore • Preview shows archived paths.' \
        "${SCRIPT_PATH} ${runtime_args} __archive-preview --run-id {1}"
  )" || return 0
  [[ -n "$selected_rows" ]] || return 0
  run_id="$(printf '%s\n' "$selected_rows" | head -1 | cut -f1)"
  if confirm_action "Restore archived run ${run_id}?"; then
    undo_run "$run_id"
  fi
}

interactive_main() {
  local inventory_json="$1"
  local choice

  while true; do
    choice="$(interactive_choose "Projects" "Recommended Cleanup" "Sessions" "Archives" "Rescan" "Report" "Quit" || true)"
    case "$choice" in
      "Projects")
        interactive_projects "$inventory_json" 0
        if [[ "$INTERACTIVE_RESCAN_AFTER_ACTIONS" -eq 1 ]]; then
          inventory_json="$(scan_inventory)"
        fi
        ;;
      "Recommended Cleanup")
        interactive_candidates "$inventory_json"
        if [[ "$INTERACTIVE_RESCAN_AFTER_ACTIONS" -eq 1 ]]; then
          inventory_json="$(scan_inventory)"
        fi
        ;;
      "Sessions")
        interactive_sessions "$inventory_json"
        if [[ "$INTERACTIVE_RESCAN_AFTER_ACTIONS" -eq 1 ]]; then
          inventory_json="$(scan_inventory)"
        fi
        ;;
      "Archives")
        interactive_archives
        if [[ "$INTERACTIVE_RESCAN_AFTER_ACTIONS" -eq 1 ]]; then
          inventory_json="$(scan_inventory)"
        fi
        ;;
      "Rescan")
        inventory_json="$(scan_inventory)"
        ok "Rescanned Claude state."
        ;;
      "Report")
        print_report "$inventory_json"
        ;;
      *)
        break
        ;;
    esac
  done
}

run_interactive_tui() {
  local inventory_json="$1"
  local require_tui="${2:-0}"
  local script_path="${SCRIPT_DIR}/scripts/interactive_tui.py"
  local -a args=()

  if [[ ! -r "$script_path" ]]; then
    [[ "$require_tui" -eq 1 ]] && die "Missing interactive TUI script: $script_path"
    return 1
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    [[ "$require_tui" -eq 1 ]] && die "python3 is required for the interactive TUI."
    return 1
  fi
  if [[ ! -t 0 || ! -t 1 || -z "${TERM:-}" || "${TERM:-}" == "dumb" ]]; then
    [[ "$require_tui" -eq 1 ]] && die "The interactive TUI requires a real terminal. Re-run with --legacy."
    return 1
  fi

  args=(
    python3 "$script_path"
    --script-path "$SCRIPT_PATH"
    --inventory "$inventory_json"
    --root "$ROOT"
    --cache-base "$CACHE_BASE"
    --state-file "$STATE_FILE"
    --rescan-after-actions "$INTERACTIVE_RESCAN_AFTER_ACTIONS"
  )
  if [[ "$USE_CONFIG" -eq 1 ]]; then
    args+=(--config "$CONFIG_FILE")
  else
    args+=(--no-config)
  fi
  if [[ "$FORCE" -eq 1 ]]; then
    args+=(--force)
  fi

  "${args[@]}"
}
