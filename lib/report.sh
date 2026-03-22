print_report() {
  local inventory_json="$1"
  local top_projects_limit="${REPORT_TOP_PROJECTS_LIMIT:-10}"
  printf 'Run ID:        %s\n' "$(jq -r '.run_id' "$inventory_json")"
  printf 'Generated At:  %s\n' "$(jq -r '.generated_at' "$inventory_json")"
  printf 'Root:          %s\n' "$(jq -r '.root' "$inventory_json")"
  printf 'Root Size:     %s\n' "$(human_bytes "$(jq -r '.root_size_bytes' "$inventory_json")")"
  printf 'Projects:      %s\n' "$(jq -r '.stats.projects' "$inventory_json")"
  printf 'Sessions:      %s\n' "$(jq -r '.stats.sessions' "$inventory_json")"
  printf 'Candidates:    %s\n' "$(jq -r '.stats.recommended_candidates' "$inventory_json")"
  printf 'Recoverable:   %s\n' "$(human_bytes "$(jq -r '.stats.recommended_bytes' "$inventory_json")")"
  printf '\nTop Projects:\n'
  jq -r --argjson top_projects_limit "$top_projects_limit" '
    .projects
    | sort_by(.footprint_bytes) | reverse | .[:$top_projects_limit]
    | .[]
    | [(.name // .id), (.workspace_group // "-"), (.footprint_bytes|tostring), (.session_count|tostring), (.last_used_at)] | @tsv
  ' "$inventory_json" | while IFS=$'\t' read -r project_name workspace_group size_bytes session_count last_used_at; do
    project_name="$(ellipsize_middle "$project_name" 22)"
    workspace_group="$(ellipsize_middle "$workspace_group" 24)"
    printf '  %-22s %-24s %10s  %3s sessions  %s\n' \
      "$project_name" "$workspace_group" "$(human_bytes "$size_bytes")" "$session_count" "$last_used_at"
  done
}

candidate_paths_by_ids() {
  local inventory_json="$1"
  shift
  local ids_json
  ids_json="$(printf '%s\n' "$@" | jq -R . | jq -s .)"
  jq -r --argjson ids "$ids_json" '
    .candidates
    | map(select(.id as $id | $ids | index($id)))
    | .[]
    | .paths[]
  ' "$inventory_json"
}

project_paths_by_ids() {
  local inventory_json="$1"
  shift
  local ids_json
  ids_json="$(printf '%s\n' "$@" | jq -R . | jq -s .)"
  jq -r --argjson ids "$ids_json" '
    .projects
    | map(select(.id as $id | $ids | index($id)))
    | .[]
    | .path
  ' "$inventory_json"
  jq -r --argjson ids "$ids_json" '
    .sessions
    | map(select(.project_id as $id | $ids | index($id)))
    | .[]
    | [.debug_path, .file_history_path, .session_env_path]
    | .[]
    | select(length > 0)
  ' "$inventory_json"
}

session_paths_by_pairs() {
  local inventory_json="$1"
  shift
  local pairs_json
  pairs_json="$(printf '%s\n' "$@" | jq -R 'split("/") | {project_id: .[0], session_id: .[1]}' | jq -s .)"
  jq -r --argjson pairs "$pairs_json" '
    .sessions
    | map(. as $session | select(any($pairs[]; .project_id == $session.project_id and .session_id == $session.id)))
    | .[]
    | .paths[]
  ' "$inventory_json"
}

project_rows() {
  local inventory_json="$1" recommended_only="${2:-0}"
  jq -r --argjson recommended_only "$recommended_only" '
    . as $root
    | $root.projects
    | map(
        . as $project
        | . + {
            reclaimable_bytes: (
              [$root.candidates[] | select((.project_id // "") == $project.id and (.recommended == true)) | .size_bytes] | add // 0
            )
          }
      )
    | map(select(($recommended_only == 0) or (.reclaimable_bytes > 0)))
    | sort_by((.workspace_group // "-"), -(.reclaimable_bytes), -(.footprint_bytes), (.name // .id))
    | .[]
    | [
        .id,
        (.pinned|tostring),
        (.workspace_group // "-"),
        (.name // .id),
        (.footprint_bytes|tostring),
        (.reclaimable_bytes|tostring),
        (.session_count|tostring),
        (.age_days|tostring)
      ]
    | @tsv
  ' "$inventory_json" | while IFS=$'\t' read -r project_id pinned workspace_group project_name size_bytes reclaimable_bytes session_count age_days; do
    local status
    status="$(project_status_badge "$pinned" "$reclaimable_bytes")"
    workspace_group="$(ellipsize_middle "$workspace_group" 24)"
    project_name="$(ellipsize_middle "$project_name" 24)"
    printf '%s\t%s %-24s %-24s %9s %9s %4ss %4sd\n' \
      "$project_id" "$status" "$project_name" "$workspace_group" "$(human_bytes "$size_bytes")" \
      "$(human_bytes "$reclaimable_bytes")" "$session_count" "$age_days"
  done
}

session_rows() {
  local inventory_json="$1" project_filter="${2:-}" recommended_only="${3:-0}"
  jq -r --arg project_filter "$project_filter" --argjson recommended_only "$recommended_only" '
    . as $root
    | $root.sessions
    | map(select(($project_filter == "") or (.project_id == $project_filter)))
    | map(
        . as $session
        | . + {
            recommended: any($root.candidates[]; ((.session_id // "") == $session.id) and ((.project_id // "") == $session.project_id) and (.recommended == true)),
            project_name: ([ $root.projects[] | select(.id == $session.project_id) | (.name // .id) ][0] // $session.project_id),
            workspace_group: (if (.workspace_group // "") != "" then .workspace_group else ([ $root.projects[] | select(.id == $session.project_id) | (.workspace_group // "-") ][0] // "-") end),
            session_name: (
              if (.display_name // "") != "" and .display_name != ([ $root.projects[] | select(.id == $session.project_id) | (.name // .id) ][0] // "") then
                .display_name
              else
                (.id[0:8] // .id)
              end
            ),
            pinned: ([ $root.projects[] | select(.id == $session.project_id) | .pinned ][0] // false)
          }
      )
    | map(select(($recommended_only == 0) or .recommended))
    | sort_by(.workspace_group, .project_name, -(.recommended|if . then 1 else 0 end), -(.last_used_epoch))
    | .[]
    | [
        .project_id,
        .id,
        (.pinned|tostring),
        (.recommended|tostring),
        .project_name,
        .workspace_group,
        .session_name,
        (.size_bytes|tostring),
        (.age_days|tostring)
      ]
    | @tsv
  ' "$inventory_json" | while IFS=$'\t' read -r project_id session_id pinned recommended project_name workspace_group session_name size_bytes age_days; do
    local status
    status="$(session_status_badge "$pinned" "$recommended")"
    project_name="$(ellipsize_middle "$project_name" 18)"
    workspace_group="$(ellipsize_middle "$workspace_group" 22)"
    session_name="$(ellipsize_middle "$session_name" 14)"
    printf '%s\t%s %-18s %-14s %-22s %9s %4sd\n' \
      "${project_id}/${session_id}" "$status" "$project_name" "$session_name" "$workspace_group" \
      "$(human_bytes "$size_bytes")" "$age_days"
  done
}

candidate_rows() {
  local inventory_json="$1"
  jq -r '
    . as $root
    |
    .candidates
    | map(select(.recommended))
    | map(
        . as $candidate
        | . + (
            if $candidate.type == "project" then
              {
                display_label: ([ $root.projects[] | select(.id == $candidate.project_id) | (.name // .id) ][0] // ($candidate.label // $candidate.project_id)),
                display_hint: ([ $root.projects[] | select(.id == $candidate.project_id) | (.workspace_group // "-") ][0] // "-")
              }
            elif $candidate.type == "session" then
              {
                display_label: (([ $root.projects[] | select(.id == $candidate.project_id) | (.name // .id) ][0] // $candidate.project_id) + " / " + ($candidate.session_id[0:8] // $candidate.session_id)),
                display_hint: ([ $root.projects[] | select(.id == $candidate.project_id) | (.workspace_group // "-") ][0] // "-")
              }
            else
              {
                display_label: $candidate.label,
                display_hint: ((($candidate.paths // [])[0]) // "-")
              }
            end
          )
      )
    | sort_by(
        (if .type == "project" then 0 elif .type == "session" then 1 else 2 end),
        .display_hint,
        -(.size_bytes),
        .display_label
      )
    | .[]
    | [.id, .type, .display_label, .display_hint, (.size_bytes|tostring), (.age_days|tostring), .reason] | @tsv
  ' "$inventory_json" | while IFS=$'\t' read -r candidate_id type label path_hint size_bytes age_days reason; do
    local type_badge
    type_badge="$(candidate_type_badge "$type")"
    label="$(ellipsize_middle "$label" 24)"
    if [[ "$type" == "artifact" && "$path_hint" != "-" ]]; then
      path_hint="$(path_display_hint "$path_hint" 24)"
    else
      path_hint="$(ellipsize_middle "$path_hint" 24)"
    fi
    printf '%s\t%s %-24s %-24s %9s %4sd\n' \
      "$candidate_id" "$type_badge" "$label" "$path_hint" "$(human_bytes "$size_bytes")" "$age_days"
  done
}

archive_rows() {
  find "$ARCHIVE_BASE" -mindepth 2 -maxdepth 2 -type f -name manifest.json 2>/dev/null | sort | while IFS= read -r manifest; do
    jq -r '[.run_id, .action, .selection_kind, (.entry_count|tostring), (.total_bytes|tostring), .created_at] | @tsv' "$manifest" \
      | while IFS=$'\t' read -r run_id action selection_kind entry_count total_bytes created_at; do
          printf '%s\t%-8s %-12s %6s %10s %s\n' \
            "$run_id" "$action" "$selection_kind" "$entry_count" "$(human_bytes "$total_bytes")" "$created_at"
        done
  done
}

preview_project() {
  local inventory_json="$1" project_id="$2"
  local meta
  meta="$(jq -r --arg project_id "$project_id" '
    . as $root
    | ($root.projects[] | select(.id == $project_id)) as $project
    | {
        name: ($project.name // $project.id),
        id: $project.id,
        workspace_group: ($project.workspace_group // "-"),
        source_path: ($project.source_path // "unknown"),
        pinned: $project.pinned,
        footprint_bytes: $project.footprint_bytes,
        size_bytes: $project.size_bytes,
        external_size_bytes: $project.external_size_bytes,
        session_count: $project.session_count,
        last_used_at: $project.last_used_at,
        age_days: $project.age_days,
        reclaimable_bytes: ([ $root.candidates[] | select((.project_id // "") == $project.id and .recommended) | .size_bytes ] | add // 0),
        reclaimable_count: ([ $root.candidates[] | select((.project_id // "") == $project.id and .recommended) ] | length)
      }
  ' "$inventory_json")"
  [[ -n "$meta" && "$meta" != "null" ]] || return 0

  printf 'Project:      %s\n' "$(jq -r '.name' <<<"$meta")"
  printf 'Workspace:    %s\n' "$(jq -r '.workspace_group' <<<"$meta")"
  printf 'Internal ID:  %s\n' "$(jq -r '.id' <<<"$meta")"
  printf 'Source:       %s\n' "$(jq -r '.source_path' <<<"$meta")"
  printf 'Status:       %s\n' "$(if jq -e '.pinned' <<<"$meta" >/dev/null; then printf 'Pinned'; else printf 'Active'; fi)"
  printf 'Footprint:    %s\n' "$(human_bytes "$(jq -r '.footprint_bytes' <<<"$meta")")"
  printf 'Project dir:  %s\n' "$(human_bytes "$(jq -r '.size_bytes' <<<"$meta")")"
  printf 'External:     %s\n' "$(human_bytes "$(jq -r '.external_size_bytes' <<<"$meta")")"
  printf 'Reclaimable:  %s across %s candidate(s)\n' \
    "$(human_bytes "$(jq -r '.reclaimable_bytes' <<<"$meta")")" "$(jq -r '.reclaimable_count' <<<"$meta")"
  printf 'Sessions:     %s\n' "$(jq -r '.session_count' <<<"$meta")"
  printf 'Last used:    %s\n' "$(jq -r '.last_used_at' <<<"$meta")"
  printf 'Age:          %sd\n' "$(jq -r '.age_days' <<<"$meta")"

  printf '\nMemory Files:\n'
  jq -r --arg project_id "$project_id" '.projects[] | select(.id == $project_id) | .memory_files[]? // empty' "$inventory_json" | sed 's/^/  /'
  printf '\nTop Sessions:\n'
  jq -r --arg project_id "$project_id" --argjson top_sessions "$PROJECT_PREVIEW_TOP_SESSIONS" '
    . as $root
    | $root.sessions
    | map(select(.project_id == $project_id))
    | sort_by(.size_bytes) | reverse | .[:$top_sessions]
    | .[]
    | [
        (if (.display_name // "") != "" and .display_name != ([ $root.projects[] | select(.id == $project_id) | (.name // .id) ][0] // "") then .display_name else (.id[0:8] // .id) end),
        .id,
        (.size_bytes|tostring),
        (.age_days|tostring),
        .last_used_at
      ] | @tsv
  ' "$inventory_json" | while IFS=$'\t' read -r session_name session_id size_bytes age_days last_used_at; do
    session_name="$(ellipsize_middle "$session_name" 18)"
    printf '  %-18s %8s %4sd %s\n' "$session_name" "$(human_bytes "$size_bytes")" "$age_days" "$last_used_at"
  done
  printf '\nRecommended Candidates:\n'
  jq -r --arg project_id "$project_id" '
    .candidates[]
    | select(.project_id == $project_id and .recommended)
    | [
        .type,
        (if .type == "session" then (.session_id[0:8] // .label) else (.label // .type) end),
        (.size_bytes|tostring),
        .reason
      ] | @tsv
  ' "$inventory_json" | while IFS=$'\t' read -r type label size_bytes reason; do
    label="$(ellipsize_middle "$label" 16)"
    printf '  %-8s %-16s %9s  %s\n' "$type" "$label" "$(human_bytes "$size_bytes")" "$reason"
  done
}

preview_session() {
  local inventory_json="$1" project_id="$2" session_id="$3"
  local meta
  meta="$(jq -r --arg project_id "$project_id" --arg session_id "$session_id" '
    . as $root
    |
    .sessions[]
    | select(.project_id == $project_id and .id == $session_id)
    | {
        project_name: ([ $root.projects[] | select(.id == $project_id) | (.name // .id) ][0] // $project_id),
        workspace_group: (if (.workspace_group // "") != "" then .workspace_group else ([ $root.projects[] | select(.id == $project_id) | (.workspace_group // "-") ][0] // "-") end),
        pinned: ([ $root.projects[] | select(.id == $project_id) | .pinned ][0] // false),
        recommended: any($root.candidates[]; ((.session_id // "") == $session_id) and ((.project_id // "") == $project_id) and (.recommended == true)),
        project_id,
        id,
        cwd,
        display_name,
        path_hint,
        size_bytes,
        age_days,
        last_used_at,
        breakdown,
        paths
      }
  ' "$inventory_json")"
  [[ -n "$meta" && "$meta" != "null" ]] || return 0

  printf 'Project:      %s\n' "$(jq -r '.project_name' <<<"$meta")"
  printf 'Workspace:    %s\n' "$(jq -r '.workspace_group' <<<"$meta")"
  printf 'Session:      %s\n' "$(jq -r '.id' <<<"$meta")"
  printf 'Label:        %s\n' "$(jq -r 'if (.display_name // "") != "" then .display_name else .id end' <<<"$meta")"
  printf 'Source:       %s\n' "$(jq -r '(.cwd // .path_hint // "-")' <<<"$meta")"
  printf 'Status:       %s\n' "$(if jq -e '.pinned' <<<"$meta" >/dev/null; then printf 'Pinned project'; elif jq -e '.recommended' <<<"$meta" >/dev/null; then printf 'Recommended'; else printf 'Kept'; fi)"
  printf 'Bundle size:  %s\n' "$(human_bytes "$(jq -r '.size_bytes' <<<"$meta")")"
  printf 'Last used:    %s\n' "$(jq -r '.last_used_at' <<<"$meta")"
  printf 'Age:          %sd\n' "$(jq -r '.age_days' <<<"$meta")"

  printf '\nBreakdown:\n'
  printf '  JSONL:        %s\n' "$(human_bytes "$(jq -r '.breakdown.jsonl_size' <<<"$meta")")"
  printf '  Session dir:  %s\n' "$(human_bytes "$(jq -r '.breakdown.session_dir_size' <<<"$meta")")"
  printf '  Subagents:    %s\n' "$(human_bytes "$(jq -r '.breakdown.subagents_size' <<<"$meta")")"
  printf '  Tool results: %s\n' "$(human_bytes "$(jq -r '.breakdown.tool_results_size' <<<"$meta")")"
  printf '  Debug:        %s\n' "$(human_bytes "$(jq -r '.breakdown.debug_size' <<<"$meta")")"
  printf '  File history: %s\n' "$(human_bytes "$(jq -r '.breakdown.file_history_size' <<<"$meta")")"
  printf '  Session env:  %s\n' "$(human_bytes "$(jq -r '.breakdown.session_env_size' <<<"$meta")")"

  printf '\nPaths:\n'
  jq -r '.paths[]?' <<<"$meta" | sed 's/^/  /'
}

preview_candidate() {
  local inventory_json="$1" candidate_id="$2"
  local meta
  meta="$(jq -r --arg candidate_id "$candidate_id" '
    . as $root
    | ($root.candidates[] | select(.id == $candidate_id)) as $candidate
    | $candidate + (
        if $candidate.type == "project" then
          {
            display_label: ([ $root.projects[] | select(.id == $candidate.project_id) | (.name // .id) ][0] // ($candidate.label // $candidate.project_id)),
            workspace_group: ([ $root.projects[] | select(.id == $candidate.project_id) | (.workspace_group // "-") ][0] // "-")
          }
        elif $candidate.type == "session" then
          {
            display_label: (([ $root.projects[] | select(.id == $candidate.project_id) | (.name // .id) ][0] // $candidate.project_id) + " / " + ($candidate.session_id[0:8] // $candidate.session_id)),
            workspace_group: ([ $root.projects[] | select(.id == $candidate.project_id) | (.workspace_group // "-") ][0] // "-")
          }
        else
          {
            display_label: $candidate.label,
            workspace_group: "-"
          }
        end
      )
  ' "$inventory_json")"
  [[ -n "$meta" && "$meta" != "null" ]] || return 0

  printf 'Type:         %s\n' "$(jq -r '.type' <<<"$meta")"
  printf 'Target:       %s\n' "$(jq -r '.display_label' <<<"$meta")"
  printf 'Workspace:    %s\n' "$(jq -r '.workspace_group' <<<"$meta")"
  printf 'Action:       %s\n' "$(jq -r '.action' <<<"$meta")"
  printf 'Recommended:  %s\n' "$(jq -r '.recommended' <<<"$meta")"
  printf 'Size:         %s\n' "$(human_bytes "$(jq -r '.size_bytes' <<<"$meta")")"
  printf 'Age:          %sd\n' "$(jq -r '.age_days' <<<"$meta")"
  printf 'Reason:       %s\n' "$(jq -r '.reason' <<<"$meta")"
  if jq -e '.artifact_kind? != null' <<<"$meta" >/dev/null; then
    printf 'Artifact:     %s\n' "$(jq -r '.artifact_kind' <<<"$meta")"
  fi

  printf '\nPaths:\n'
  jq -r '.paths[]?' <<<"$meta" | sed 's/^/  /'
}

preview_archive() {
  local run_id="$1"
  local manifest="${ARCHIVE_BASE}/${run_id}/manifest.json"
  [[ -f "$manifest" ]] || exit 0
  printf 'Run ID:       %s\n' "$(jq -r '.run_id' "$manifest")"
  printf 'Created:      %s\n' "$(jq -r '.created_at' "$manifest")"
  printf 'Action:       %s\n' "$(jq -r '.action' "$manifest")"
  printf 'Selection:    %s\n' "$(jq -r '.selection_kind' "$manifest")"
  printf 'Entries:      %s\n' "$(jq -r '.entry_count' "$manifest")"
  printf 'Total:        %s\n' "$(human_bytes "$(jq -r '.total_bytes' "$manifest")")"
  printf 'Archive dir:  %s\n' "$(jq -r '.archive_dir' "$manifest")"
  printf '\nRestores:\n'
  jq -r --argjson preview_entries "$ARCHIVE_PREVIEW_ENTRIES" '.entries[:$preview_entries][] | [.original_path, .size_bytes] | @tsv' "$manifest" \
    | while IFS=$'\t' read -r original_path size_bytes; do
        printf '  %-40s %9s\n' "$(ellipsize_middle "$original_path" 40)" "$(human_bytes "$size_bytes")"
      done
}
