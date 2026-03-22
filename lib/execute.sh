execute_paths() {
  local selection_kind="$1" action="$2" label="$3"
  shift 3
  local -a input_paths=("$@")
  local -a final_paths=()
  local path
  local run_id archive_dir manifest_entries manifest_file total_bytes=0 entry_count=0

  check_running_processes

  while IFS= read -r path; do
    [[ -n "$path" ]] && final_paths+=("$path")
  done < <(normalize_unique_paths "${input_paths[@]}")

  ((${#final_paths[@]} > 0)) || die "Nothing to ${action}."

  run_id="$(new_run_id)"
  archive_dir="${ARCHIVE_BASE}/${run_id}"
  ensure_dir "$archive_dir"
  manifest_entries="${archive_dir}/entries.ndjson"
  : >"$manifest_entries"

  for path in "${final_paths[@]}"; do
    local size_bytes archive_path safe_path
    safe_path="$(require_managed_existing_path "$path" "$action target")" || return 1
    size_bytes="$(path_size_bytes "$safe_path")"
    total_bytes=$((total_bytes + size_bytes))
    if [[ "$action" == "archive" ]]; then
      archive_path="${archive_dir}/files${safe_path}"
      ensure_dir "$(dirname -- "$archive_path")"
      mv "$safe_path" "$archive_path"
      jq -nc \
        --arg original_path "$safe_path" \
        --arg archive_path "$archive_path" \
        --arg action "$action" \
        --arg selection_kind "$selection_kind" \
        --arg label "$label" \
        --argjson size_bytes "$size_bytes" \
        '{
          action: $action,
          selection_kind: $selection_kind,
          label: $label,
          original_path: $original_path,
          archive_path: $archive_path,
          size_bytes: $size_bytes
        }' >>"$manifest_entries"
    else
      rm -rf --one-file-system "$safe_path"
      jq -nc \
        --arg original_path "$safe_path" \
        --arg action "$action" \
        --arg selection_kind "$selection_kind" \
        --arg label "$label" \
        --argjson size_bytes "$size_bytes" \
        '{
          action: $action,
          selection_kind: $selection_kind,
          label: $label,
          original_path: $original_path,
          archive_path: null,
          size_bytes: $size_bytes
        }' >>"$manifest_entries"
    fi
    entry_count=$((entry_count + 1))
  done

  manifest_file="${archive_dir}/manifest.json"
  jq -n \
    --arg run_id "$run_id" \
    --arg action "$action" \
    --arg selection_kind "$selection_kind" \
    --arg label "$label" \
    --arg created_at "$(date --iso-8601=seconds)" \
    --arg archive_dir "$archive_dir" \
    --argjson total_bytes "$total_bytes" \
    --argjson entry_count "$entry_count" \
    --slurpfile entries "$manifest_entries" \
    '{
      run_id: $run_id,
      action: $action,
      selection_kind: $selection_kind,
      label: $label,
      created_at: $created_at,
      archive_dir: $archive_dir,
      total_bytes: $total_bytes,
      entry_count: $entry_count,
      entries: $entries
    }' >"$manifest_file"

  rm -f "$manifest_entries"
  printf '%b[ ok ]%b %s\n' "$GRN" "$RST" "Completed ${action}: ${entry_count} paths, $(human_bytes "$total_bytes")" >&2
  printf '%s\n' "$manifest_file"
}

apply_recommended() {
  local inventory_json="$1"
  local -a candidate_ids=()
  local -a paths=()
  local manifest_file path

  while IFS= read -r path; do
    candidate_ids+=("$path")
  done < <(jq -r '.candidates[] | select(.recommended) | .id' "$inventory_json")

  ((${#candidate_ids[@]} > 0)) || die "No recommended candidates found."

  while IFS= read -r path; do
    [[ -n "$path" ]] && paths+=("$path")
  done < <(candidate_paths_by_ids "$inventory_json" "${candidate_ids[@]}")

  if [[ "$ACTION_MODE" == "delete" && "$FORCE" -ne 1 ]]; then
    die "--action delete requires --force"
  fi

  manifest_file="$(execute_paths "recommended" "$ACTION_MODE" "recommended-candidates" "${paths[@]}")"
  log "Manifest: $manifest_file"
}

undo_run() {
  local run_id="$1"
  local manifest_file="${ARCHIVE_BASE}/${run_id}/manifest.json"
  local original_path archive_path

  [[ -f "$manifest_file" ]] || die "Manifest not found for run: $run_id"
  if [[ "$(jq -r '.action' "$manifest_file")" != "archive" ]]; then
    die "Run $run_id used delete mode and cannot be restored."
  fi

  while IFS=$'\t' read -r original_path archive_path; do
    require_restore_target_path "$original_path"
    archive_path="$(require_archive_source_path "$run_id" "$archive_path")" || return 1
    [[ -e "$archive_path" ]] || {
      warn "Missing archived path: $archive_path"
      continue
    }
    if [[ -e "$original_path" ]]; then
      if [[ "$FORCE" -eq 1 ]]; then
        rm -rf --one-file-system "$original_path"
      else
        warn "Skipping existing path during undo: $original_path"
        continue
      fi
    fi
    ensure_dir "$(dirname -- "$original_path")"
    mv "$archive_path" "$original_path"
    ok "Restored: $original_path"
  done < <(
    jq -r '.entries[] | [.original_path, .archive_path] | @tsv' "$manifest_file"
  )
}

execute_project_selection() {
  local inventory_json="$1" action="$2"
  shift 2
  local -a project_ids=("$@")
  local -a paths=()
  local path manifest_file

  while IFS= read -r path; do
    [[ -n "$path" ]] && paths+=("$path")
  done < <(project_paths_by_ids "$inventory_json" "${project_ids[@]}")

  manifest_file="$(execute_paths "project" "$action" "$(printf '%s,' "${project_ids[@]}" | sed 's/,$//')" "${paths[@]}")"
  log "Manifest: $manifest_file"
}

execute_session_selection() {
  local inventory_json="$1" action="$2"
  shift 2
  local -a session_pairs=("$@")
  local -a paths=()
  local path manifest_file

  while IFS= read -r path; do
    [[ -n "$path" ]] && paths+=("$path")
  done < <(session_paths_by_pairs "$inventory_json" "${session_pairs[@]}")

  manifest_file="$(execute_paths "session" "$action" "$(printf '%s,' "${session_pairs[@]}" | sed 's/,$//')" "${paths[@]}")"
  log "Manifest: $manifest_file"
}

execute_candidate_selection() {
  local inventory_json="$1" action="$2"
  shift 2
  local -a candidate_ids=("$@")
  local -a paths=()
  local path manifest_file

  while IFS= read -r path; do
    [[ -n "$path" ]] && paths+=("$path")
  done < <(candidate_paths_by_ids "$inventory_json" "${candidate_ids[@]}")

  manifest_file="$(execute_paths "candidate" "$action" "$(printf '%s,' "${candidate_ids[@]}" | sed 's/,$//')" "${paths[@]}")"
  log "Manifest: $manifest_file"
}
