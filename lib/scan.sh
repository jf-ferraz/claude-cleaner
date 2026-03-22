project_memory_files() {
  local project_dir="$1"
  local -a files=()
  local candidate
  while IFS= read -r -d '' candidate; do
    files+=("$candidate")
  done < <(
    find "$project_dir" -maxdepth 2 -type f \
      \( -path "$project_dir/memory/*" -o -name 'CLAUDE.md' -o -name 'MEMORY.md' -o -name 'project_todo.md' \) \
      -print0 2>/dev/null || true
  )
  printf '%s\0' "${files[@]}"
}

collect_project_session_ids() {
  local project_dir="$1"
  find "$project_dir" -maxdepth 1 -type f -name '*.jsonl' -printf '%f\n' 2>/dev/null \
    | sed 's/\.jsonl$//' \
    | sort
}

scan_ephemeral_root() {
  local artifacts_ndjson="$1" kind="$2" path="$3" retention="$4"
  local child last_epoch age_days size_bytes artifact_id label

  [[ -e "$path" ]] || return 0

  if [[ -f "$path" ]]; then
    last_epoch="$(stat_mtime "$path")"
    age_days="$(age_days_from_epoch "$last_epoch")"
    ((age_days >= retention)) || return 0
    size_bytes="$(path_size_bytes "$path")"
    artifact_id="artifact:${kind}:$(basename -- "$path")"
    jq -nc \
      --arg id "$artifact_id" \
      --arg kind "$kind" \
      --arg label "$(basename -- "$path")" \
      --arg path "$path" \
      --arg last_used_at "$(format_epoch "$last_epoch")" \
      --argjson size_bytes "$size_bytes" \
      --argjson last_used_epoch "$last_epoch" \
      --argjson age_days "$age_days" \
      --argjson paths "$(json_array_from_paths "$path")" \
      '{
        id: $id,
        kind: $kind,
        label: $label,
        path: $path,
        size_bytes: $size_bytes,
        last_used_epoch: $last_used_epoch,
        last_used_at: $last_used_at,
        age_days: $age_days,
        paths: $paths
      }' >>"$artifacts_ndjson"
    return 0
  fi

  while IFS= read -r -d '' child; do
    last_epoch="$(stat_mtime "$child")"
    age_days="$(age_days_from_epoch "$last_epoch")"
    ((age_days >= retention)) || continue
    size_bytes="$(path_size_bytes "$child")"
    label="$(basename -- "$child")"
    artifact_id="artifact:${kind}:${label}"
    jq -nc \
      --arg id "$artifact_id" \
      --arg kind "$kind" \
      --arg label "$label" \
      --arg path "$child" \
      --arg last_used_at "$(format_epoch "$last_epoch")" \
      --argjson size_bytes "$size_bytes" \
      --argjson last_used_epoch "$last_epoch" \
      --argjson age_days "$age_days" \
      --argjson paths "$(json_array_from_paths "$child")" \
      '{
        id: $id,
        kind: $kind,
        label: $label,
        path: $path,
        size_bytes: $size_bytes,
        last_used_epoch: $last_used_epoch,
        last_used_at: $last_used_at,
        age_days: $age_days,
        paths: $paths
      }' >>"$artifacts_ndjson"
  done < <(find "$path" -mindepth 1 -maxdepth 1 -print0 2>/dev/null || true)
}

scan_orphan_artifacts() {
  local artifacts_ndjson="$1"
  local seen_name="$2"
  local -n seen_ref="$seen_name"
  local path artifact_id size_bytes last_epoch age_days
  local kind related_session_id

  local debug_dir="${ROOT}/debug"
  if [[ -d "$debug_dir" ]]; then
    while IFS= read -r -d '' path; do
      related_session_id="$(basename -- "$path")"
      related_session_id="${related_session_id%.txt}"
      [[ -z "${seen_ref[$related_session_id]+x}" ]] || continue
      size_bytes="$(path_size_bytes "$path")"
      last_epoch="$(stat_mtime "$path")"
      age_days="$(age_days_from_epoch "$last_epoch")"
      artifact_id="artifact:debug:${related_session_id}"
      jq -nc \
        --arg id "$artifact_id" \
        --arg kind "debug_orphan" \
        --arg label "$related_session_id" \
        --arg path "$path" \
        --arg last_used_at "$(format_epoch "$last_epoch")" \
        --argjson size_bytes "$size_bytes" \
        --argjson last_used_epoch "$last_epoch" \
        --argjson age_days "$age_days" \
        --argjson paths "$(json_array_from_paths "$path")" \
        '{
          id: $id,
          kind: $kind,
          label: $label,
          path: $path,
          size_bytes: $size_bytes,
          last_used_epoch: $last_used_epoch,
          last_used_at: $last_used_at,
          age_days: $age_days,
          paths: $paths
        }' >>"$artifacts_ndjson"
    done < <(find "$debug_dir" -maxdepth 1 -type f -name '*.txt' -print0 2>/dev/null || true)
  fi

  local file_history_dir="${ROOT}/file-history"
  if [[ -d "$file_history_dir" ]]; then
    while IFS= read -r -d '' path; do
      related_session_id="$(basename -- "$path")"
      [[ -z "${seen_ref[$related_session_id]+x}" ]] || continue
      size_bytes="$(path_size_bytes "$path")"
      last_epoch="$(stat_mtime "$path")"
      age_days="$(age_days_from_epoch "$last_epoch")"
      artifact_id="artifact:file-history:${related_session_id}"
      jq -nc \
        --arg id "$artifact_id" \
        --arg kind "file_history_orphan" \
        --arg label "$related_session_id" \
        --arg path "$path" \
        --arg last_used_at "$(format_epoch "$last_epoch")" \
        --argjson size_bytes "$size_bytes" \
        --argjson last_used_epoch "$last_epoch" \
        --argjson age_days "$age_days" \
        --argjson paths "$(json_array_from_paths "$path")" \
        '{
          id: $id,
          kind: $kind,
          label: $label,
          path: $path,
          size_bytes: $size_bytes,
          last_used_epoch: $last_used_epoch,
          last_used_at: $last_used_at,
          age_days: $age_days,
          paths: $paths
        }' >>"$artifacts_ndjson"
    done < <(find "$file_history_dir" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null || true)
  fi

  local session_env_dir="${ROOT}/session-env"
  if [[ -d "$session_env_dir" ]]; then
    while IFS= read -r -d '' path; do
      related_session_id="$(basename -- "$path")"
      [[ -z "${seen_ref[$related_session_id]+x}" ]] || continue
      size_bytes="$(path_size_bytes "$path")"
      last_epoch="$(stat_mtime "$path")"
      age_days="$(age_days_from_epoch "$last_epoch")"
      artifact_id="artifact:session-env:${related_session_id}"
      jq -nc \
        --arg id "$artifact_id" \
        --arg kind "session_env_orphan" \
        --arg label "$related_session_id" \
        --arg path "$path" \
        --arg last_used_at "$(format_epoch "$last_epoch")" \
        --argjson size_bytes "$size_bytes" \
        --argjson last_used_epoch "$last_epoch" \
        --argjson age_days "$age_days" \
        --argjson paths "$(json_array_from_paths "$path")" \
        '{
          id: $id,
          kind: $kind,
          label: $label,
          path: $path,
          size_bytes: $size_bytes,
          last_used_epoch: $last_used_epoch,
          last_used_at: $last_used_at,
          age_days: $age_days,
          paths: $paths
        }' >>"$artifacts_ndjson"
    done < <(find "$session_env_dir" -mindepth 1 -maxdepth 1 -print0 2>/dev/null || true)
  fi

  scan_ephemeral_root "$artifacts_ndjson" "plugins_cache" "${ROOT}/plugins/cache" "$EPHEMERAL_RETENTION_DAYS"
  scan_ephemeral_root "$artifacts_ndjson" "paste_cache" "${ROOT}/paste-cache" "$EPHEMERAL_RETENTION_DAYS"
  scan_ephemeral_root "$artifacts_ndjson" "shell_snapshots" "${ROOT}/shell-snapshots" "$EPHEMERAL_RETENTION_DAYS"
  scan_ephemeral_root "$artifacts_ndjson" "telemetry" "${ROOT}/telemetry" "$EPHEMERAL_RETENTION_DAYS"
}

build_candidates() {
  local projects_ndjson="$1" sessions_ndjson="$2" artifacts_ndjson="$3" candidates_ndjson="$4"
  local keep_budget_bytes project_id project_path project_age_days project_size project_footprint pinned reason paths_json
  local project_session_ids_json project_external_paths_json
  local -A recent_projects=()
  local recent_id
  local session_id session_age_days session_size session_reason session_paths_json session_project_size
  local project_min_bytes session_min_bytes artifact_min_bytes

  keep_budget_bytes="$(project_size_budget_bytes)"
  project_min_bytes=$((PROJECT_MIN_SIZE_MB * 1024 * 1024))
  session_min_bytes=$((SESSION_MIN_SIZE_MB * 1024 * 1024))
  artifact_min_bytes=$((ARTIFACT_MIN_SIZE_KB * 1024))

  while IFS= read -r recent_id; do
    [[ -n "$recent_id" ]] && recent_projects["$recent_id"]=1
  done < <(
    jq -r --argjson keep "$KEEP_RECENT_PROJECTS" '
      sort_by(.last_used_epoch) | reverse | .[:$keep] | .[].id
    ' <(jq -s . "$projects_ndjson")
  )

  while IFS=$'\t' read -r project_id project_path project_age_days project_size project_footprint pinned; do
    [[ -n "$project_id" ]] || continue
    if [[ "$pinned" == "true" ]]; then
      continue
    fi

    if ((project_footprint >= project_min_bytes)) && ((project_age_days >= PROJECT_RETENTION_DAYS)) && [[ -z "${recent_projects[$project_id]+x}" ]]; then
      project_session_ids_json="$(jq -c --arg project_id "$project_id" '
        [.[] | select(.project_id == $project_id) | .id]
      ' <(jq -s . "$sessions_ndjson"))"
      project_external_paths_json="$(jq -c --arg project_id "$project_id" '
        [.[] | select(.project_id == $project_id) | [.debug_path, .file_history_path, .session_env_path] | .[] | select(length > 0)]
      ' <(jq -s . "$sessions_ndjson"))"
      paths_json="$(jq -nc --arg project_path "$project_path" --argjson extra "$project_external_paths_json" '
        [$project_path] + $extra
      ')"
      reason="project inactive for ${project_age_days}d and outside keep-recent window"
      jq -nc \
        --arg id "candidate:project:${project_id}" \
        --arg type "project" \
        --arg project_id "$project_id" \
        --arg label "$project_id" \
        --arg reason "$reason" \
        --arg action "archive" \
        --argjson recommended true \
        --argjson size_bytes "$project_footprint" \
        --argjson age_days "$project_age_days" \
        --argjson paths "$paths_json" \
        --argjson session_ids "$project_session_ids_json" \
        '{
          id: $id,
          type: $type,
          project_id: $project_id,
          label: $label,
          action: $action,
          recommended: $recommended,
          size_bytes: $size_bytes,
          age_days: $age_days,
          reason: $reason,
          session_ids: $session_ids,
          paths: $paths
        }' >>"$candidates_ndjson"
      continue
    fi

    session_project_size="$project_footprint"
    while IFS=$'\t' read -r session_id session_age_days session_size session_paths_json; do
      [[ -n "$session_id" ]] || continue
      ((session_size >= session_min_bytes)) || continue
      if ((session_project_size <= keep_budget_bytes)) && ((session_age_days < SESSION_RETENTION_DAYS)); then
        continue
      fi
      if ((session_project_size > keep_budget_bytes)); then
        ((session_age_days >= SIZE_PRUNE_GRACE_DAYS)) || continue
        session_reason="project exceeds ${PROJECT_MAX_SIZE_MB}MB budget and session is older than ${SIZE_PRUNE_GRACE_DAYS}d grace"
      else
        session_reason="session older than ${SESSION_RETENTION_DAYS}d"
      fi
      jq -nc \
        --arg id "candidate:session:${project_id}:${session_id}" \
        --arg type "session" \
        --arg project_id "$project_id" \
        --arg session_id "$session_id" \
        --arg label "${project_id}/${session_id}" \
        --arg reason "$session_reason" \
        --arg action "archive" \
        --argjson recommended true \
        --argjson size_bytes "$session_size" \
        --argjson age_days "$session_age_days" \
        --argjson paths "$session_paths_json" \
        '{
          id: $id,
          type: $type,
          project_id: $project_id,
          session_id: $session_id,
          label: $label,
          action: $action,
          recommended: $recommended,
          size_bytes: $size_bytes,
          age_days: $age_days,
          reason: $reason,
          paths: $paths
        }' >>"$candidates_ndjson"
    done < <(
      jq -r \
        --arg project_id "$project_id" \
        --argjson keep "$KEEP_SESSIONS_PER_PROJECT" '
          [.[] | select(.project_id == $project_id)]
          | sort_by(.last_used_epoch) | reverse
          | .[$keep:]
          | .[]
          | [.id, (.age_days|tostring), (.size_bytes|tostring), (.paths|tojson)] | @tsv
        ' <(jq -s . "$sessions_ndjson")
    )
  done < <(
    jq -r '[.[] | [.id, .path, (.age_days|tostring), (.size_bytes|tostring), (.footprint_bytes|tostring), (.pinned|tostring)] | @tsv] | .[]' \
      <(jq -s . "$projects_ndjson")
  )

  while IFS=$'\t' read -r artifact_id kind label size_bytes age_days paths_json; do
    [[ -n "$artifact_id" ]] || continue
    ((size_bytes >= artifact_min_bytes)) || continue
    case "$kind" in
      debug_orphan)
        ((age_days >= DEBUG_RETENTION_DAYS)) || continue
        reason="orphan debug log older than ${DEBUG_RETENTION_DAYS}d"
        ;;
      file_history_orphan)
        ((age_days >= FILE_HISTORY_RETENTION_DAYS)) || continue
        reason="orphan file-history older than ${FILE_HISTORY_RETENTION_DAYS}d"
        ;;
      session_env_orphan)
        ((age_days >= SESSION_ENV_RETENTION_DAYS)) || continue
        reason="orphan session-env older than ${SESSION_ENV_RETENTION_DAYS}d"
        ;;
      *)
        ((age_days >= EPHEMERAL_RETENTION_DAYS)) || continue
        reason="ephemeral Claude artifact older than ${EPHEMERAL_RETENTION_DAYS}d"
        ;;
    esac
    jq -nc \
      --arg id "candidate:${artifact_id}" \
      --arg type "artifact" \
      --arg label "$label" \
      --arg artifact_kind "$kind" \
      --arg reason "$reason" \
      --arg action "archive" \
      --argjson recommended true \
      --argjson size_bytes "$size_bytes" \
      --argjson age_days "$age_days" \
      --argjson paths "$paths_json" \
      '{
        id: $id,
        type: $type,
        artifact_kind: $artifact_kind,
        label: $label,
        action: $action,
        recommended: $recommended,
        size_bytes: $size_bytes,
        age_days: $age_days,
        reason: $reason,
        paths: $paths
      }' >>"$candidates_ndjson"
  done < <(
    jq -r '[.[] | [.id, .kind, .label, (.size_bytes|tostring), (.age_days|tostring), (.paths|tojson)] | @tsv] | .[]' \
      <(jq -s . "$artifacts_ndjson")
  )
}

write_inventory_json() {
  local run_id="$1" run_dir="$2" projects_ndjson="$3" sessions_ndjson="$4" artifacts_ndjson="$5" candidates_ndjson="$6" inventory_json="$7"
  local root_size config_json
  root_size="$(path_size_bytes "$ROOT")"
  config_json="$(jq -nc \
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
    --argjson show_report_on_start "$(config_bool_json "$INTERACTIVE_SHOW_REPORT_ON_START")" \
    --argjson rescan_after_actions "$(config_bool_json "$INTERACTIVE_RESCAN_AFTER_ACTIONS")" \
    --argjson project_preview_top_sessions "$PROJECT_PREVIEW_TOP_SESSIONS" \
    --argjson archive_preview_entries "$ARCHIVE_PREVIEW_ENTRIES" \
    --argjson report_top_projects_limit "$REPORT_TOP_PROJECTS_LIMIT" \
    '{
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
      size_prune_grace_days: $size_prune_grace_days,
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
  )"

  jq -n \
    --arg run_id "$run_id" \
    --arg root "$ROOT" \
    --arg generated_at "$(date --iso-8601=seconds)" \
    --arg run_dir "$run_dir" \
    --arg state_file "$STATE_FILE" \
    --argjson root_size_bytes "$root_size" \
    --argjson config "$config_json" \
    --slurpfile projects "$projects_ndjson" \
    --slurpfile sessions "$sessions_ndjson" \
    --slurpfile artifacts "$artifacts_ndjson" \
    --slurpfile candidates "$candidates_ndjson" \
    '{
      run_id: $run_id,
      generated_at: $generated_at,
      run_dir: $run_dir,
      root: $root,
      state_file: $state_file,
      root_size_bytes: $root_size_bytes,
      config: $config,
      stats: {
        projects: ($projects | length),
        sessions: ($sessions | length),
        orphan_artifacts: ($artifacts | length),
        recommended_candidates: ($candidates | map(select(.recommended)) | length),
        recommended_bytes: ($candidates | map(select(.recommended) | .size_bytes) | add // 0)
      },
      projects: $projects,
      sessions: $sessions,
      artifacts: $artifacts,
      candidates: $candidates
    }' >"$inventory_json"
}

write_summary_txt() {
  local inventory_json="$1" summary_txt="$2"
  {
    printf 'Run ID: %s\n' "$(jq -r '.run_id' "$inventory_json")"
    printf 'Root: %s\n' "$(jq -r '.root' "$inventory_json")"
    printf 'Root size: %s\n' "$(human_bytes "$(jq -r '.root_size_bytes' "$inventory_json")")"
    printf 'Projects: %s\n' "$(jq -r '.stats.projects' "$inventory_json")"
    printf 'Sessions: %s\n' "$(jq -r '.stats.sessions' "$inventory_json")"
    printf 'Recommended candidates: %s\n' "$(jq -r '.stats.recommended_candidates' "$inventory_json")"
    printf 'Recommended bytes: %s\n' "$(human_bytes "$(jq -r '.stats.recommended_bytes' "$inventory_json")")"
  } >"$summary_txt"
}

scan_inventory() {
  local run_id run_dir projects_ndjson sessions_ndjson artifacts_ndjson candidates_ndjson inventory_json summary_txt
  local project_dir project_id project_dir_size project_last_epoch project_age_days pinned
  local session_id jsonl_path session_dir debug_path file_history_path session_env_path
  local jsonl_size session_dir_size subagents_path tool_results_path subagents_size tool_results_size
  local debug_size file_history_size session_env_size session_paths_json session_size session_last_epoch session_age_days
  local memory_json memory_count footprint_bytes external_bytes
  local session_cwd session_display_name session_path_hint session_workspace_group
  local project_source_path project_source_epoch project_name project_path_hint project_workspace_group
  local -A seen_session_ids=()

  run_id="$(new_run_id)"
  run_dir="$(scan_output_paths "$run_id")"
  projects_ndjson="${run_dir}/projects.ndjson"
  sessions_ndjson="${run_dir}/sessions.ndjson"
  artifacts_ndjson="${run_dir}/artifacts.ndjson"
  candidates_ndjson="${run_dir}/candidates.ndjson"
  inventory_json="${run_dir}/inventory.json"
  summary_txt="${run_dir}/summary.txt"

  : >"$projects_ndjson"
  : >"$sessions_ndjson"
  : >"$artifacts_ndjson"
  : >"$candidates_ndjson"

  ensure_state_file

  local projects_root="${ROOT}/projects"
  if [[ -d "$projects_root" ]]; then
    while IFS= read -r -d '' project_dir; do
      project_id="$(basename -- "$project_dir")"
      pinned=0
      if is_project_pinned "$project_id"; then
        pinned=1
      fi

      project_dir_size="$(path_size_bytes "$project_dir")"
      project_last_epoch="$(stat_mtime "$project_dir")"
      project_age_days="$(age_days_from_epoch "$project_last_epoch")"
      external_bytes=0
      project_source_path=""
      project_source_epoch=0
      memory_json="$(
        project_memory_files "$project_dir" | tr '\0' '\n' | sed '/^$/d' | jq -R . | jq -s .
      )"
      memory_count="$(jq 'length' <<<"$memory_json")"

      while IFS= read -r session_id; do
        [[ -n "$session_id" ]] || continue
        seen_session_ids["$session_id"]=1
        jsonl_path="${project_dir}/${session_id}.jsonl"
        session_dir="${project_dir}/${session_id}"
        debug_path="${ROOT}/debug/${session_id}.txt"
        file_history_path="${ROOT}/file-history/${session_id}"
        session_env_path="${ROOT}/session-env/${session_id}"
        subagents_path="${session_dir}/subagents"
        tool_results_path="${session_dir}/tool-results"
        session_cwd="$(jsonl_first_cwd "$jsonl_path")"
        session_display_name=""
        session_path_hint=""
        session_workspace_group=""
        if [[ -n "$session_cwd" ]]; then
          session_display_name="$(path_display_name "$session_cwd")"
          session_path_hint="$(path_display_hint "$session_cwd" 48)"
          session_workspace_group="$(path_workspace_group "$session_cwd")"
        fi

        jsonl_size="$(stat_size "$jsonl_path")"
        session_dir_size="$(path_size_bytes "$session_dir")"
        subagents_size="$(path_size_bytes "$subagents_path")"
        tool_results_size="$(path_size_bytes "$tool_results_path")"
        debug_size="$(path_size_bytes "$debug_path")"
        file_history_size="$(path_size_bytes "$file_history_path")"
        session_env_size="$(path_size_bytes "$session_env_path")"
        session_size="$(
          sum_paths_bytes "$jsonl_path" "$session_dir" "$debug_path" "$file_history_path" "$session_env_path"
        )"
        session_last_epoch="$(
          max_epoch_from_paths "$jsonl_path" "$session_dir" "$debug_path" "$file_history_path" "$session_env_path"
        )"
        session_age_days="$(age_days_from_epoch "$session_last_epoch")"
        external_bytes=$((external_bytes + debug_size + file_history_size + session_env_size))
        if ((session_last_epoch > project_last_epoch)); then
          project_last_epoch="$session_last_epoch"
          project_age_days="$(age_days_from_epoch "$project_last_epoch")"
        fi
        if [[ -n "$session_cwd" ]] && ((session_last_epoch >= project_source_epoch)); then
          project_source_path="$session_cwd"
          project_source_epoch="$session_last_epoch"
        fi
        session_paths_json="$(
          json_array_from_paths "$jsonl_path" "$session_dir" "$debug_path" "$file_history_path" "$session_env_path"
        )"

        jq -nc \
          --arg id "$session_id" \
          --arg project_id "$project_id" \
          --arg project_path "$project_dir" \
          --arg jsonl_path "$jsonl_path" \
          --arg session_dir "$session_dir" \
          --arg debug_path "$debug_path" \
          --arg file_history_path "$file_history_path" \
          --arg session_env_path "$session_env_path" \
          --arg subagents_path "$subagents_path" \
          --arg tool_results_path "$tool_results_path" \
          --arg cwd "$session_cwd" \
          --arg display_name "$session_display_name" \
          --arg path_hint "$session_path_hint" \
          --arg workspace_group "$session_workspace_group" \
          --arg last_used_at "$(format_epoch "$session_last_epoch")" \
          --argjson last_used_epoch "$session_last_epoch" \
          --argjson age_days "$session_age_days" \
          --argjson size_bytes "$session_size" \
          --argjson jsonl_size "$jsonl_size" \
          --argjson session_dir_size "$session_dir_size" \
          --argjson subagents_size "$subagents_size" \
          --argjson tool_results_size "$tool_results_size" \
          --argjson debug_size "$debug_size" \
          --argjson file_history_size "$file_history_size" \
          --argjson session_env_size "$session_env_size" \
          --argjson paths "$session_paths_json" \
          '{
            id: $id,
            project_id: $project_id,
            project_path: $project_path,
            jsonl_path: $jsonl_path,
            session_dir: $session_dir,
            debug_path: $debug_path,
            file_history_path: $file_history_path,
            session_env_path: $session_env_path,
            subagents_path: $subagents_path,
            tool_results_path: $tool_results_path,
            cwd: $cwd,
            display_name: $display_name,
            path_hint: $path_hint,
            workspace_group: $workspace_group,
            last_used_epoch: $last_used_epoch,
            last_used_at: $last_used_at,
            age_days: $age_days,
            size_bytes: $size_bytes,
            breakdown: {
              jsonl_size: $jsonl_size,
              session_dir_size: $session_dir_size,
              subagents_size: $subagents_size,
              tool_results_size: $tool_results_size,
              debug_size: $debug_size,
              file_history_size: $file_history_size,
              session_env_size: $session_env_size
            },
            paths: $paths
          }' >>"$sessions_ndjson"
      done < <(collect_project_session_ids "$project_dir")

      footprint_bytes=$((project_dir_size + external_bytes))
      project_name="$project_id"
      project_path_hint="-"
      project_workspace_group="-"
      if [[ -n "$project_source_path" ]]; then
        project_name="$(path_display_name "$project_source_path")"
        project_path_hint="$(path_display_hint "$project_source_path" 44)"
        project_workspace_group="$(path_workspace_group "$project_source_path")"
      fi
      jq -nc \
        --arg id "$project_id" \
        --arg name "$project_name" \
        --arg path "$project_dir" \
        --arg source_path "$project_source_path" \
        --arg path_hint "$project_path_hint" \
        --arg workspace_group "$project_workspace_group" \
        --arg last_used_at "$(format_epoch "$project_last_epoch")" \
        --argjson size_bytes "$project_dir_size" \
        --argjson external_size_bytes "$external_bytes" \
        --argjson footprint_bytes "$footprint_bytes" \
        --argjson last_used_epoch "$project_last_epoch" \
        --argjson age_days "$project_age_days" \
        --argjson pinned "$pinned" \
        --argjson memory_files "$memory_json" \
        --argjson memory_count "$memory_count" \
        --argjson session_count "$(jq --arg project_id "$project_id" -sc '[.[] | select(.project_id == $project_id)] | length' "$sessions_ndjson")" \
        '{
          id: $id,
          name: $name,
          path: $path,
          source_path: $source_path,
          path_hint: $path_hint,
          workspace_group: $workspace_group,
          last_used_epoch: $last_used_epoch,
          last_used_at: $last_used_at,
          age_days: $age_days,
          pinned: ($pinned == 1),
          size_bytes: $size_bytes,
          external_size_bytes: $external_size_bytes,
          footprint_bytes: $footprint_bytes,
          session_count: $session_count,
          memory_files: $memory_files,
          memory_count: $memory_count
        }' >>"$projects_ndjson"
    done < <(find "$projects_root" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null | sort -z)
  fi

  scan_orphan_artifacts "$artifacts_ndjson" seen_session_ids
  build_candidates "$projects_ndjson" "$sessions_ndjson" "$artifacts_ndjson" "$candidates_ndjson"
  write_inventory_json "$run_id" "$run_dir" "$projects_ndjson" "$sessions_ndjson" "$artifacts_ndjson" "$candidates_ndjson" "$inventory_json"
  write_summary_txt "$inventory_json" "$summary_txt"
  printf '%s\n' "$inventory_json"
}
