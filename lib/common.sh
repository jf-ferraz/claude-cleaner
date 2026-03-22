log() { printf '%b[info]%b %s\n' "$BLU" "$RST" "$*"; }
ok() { printf '%b[ ok ]%b %s\n' "$GRN" "$RST" "$*"; }
warn() { printf '%b[warn]%b %s\n' "$YEL" "$RST" "$*"; }
err() { printf '%b[err ]%b %s\n' "$RED" "$RST" "$*" >&2; }
vlog() { [[ "$VERBOSE" -eq 1 ]] && printf '%b[dbg ]%b %s\n' "$DIM" "$RST" "$*"; }

die() {
  err "$*"
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

human_bytes() {
  numfmt --to=iec-i --suffix=B --format='%.1f' "${1:-0}" 2>/dev/null || echo "${1:-0}"
}

realpath_safe() {
  realpath "$1" 2>/dev/null || readlink -f "$1" 2>/dev/null || echo "$1"
}

expand_user_path() {
  local path="$1"
  case "$path" in
    "~") printf '%s\n' "${HOME}" ;;
    "~/"*) printf '%s/%s\n' "${HOME}" "${path#~/}" ;;
    *) printf '%s\n' "$path" ;;
  esac
}

resolve_user_path() {
  local expanded
  expanded="$(expand_user_path "$1")"
  realpath_safe "$expanded"
}

abbreviate_home_path() {
  local path="$1"
  if [[ -n "${HOME:-}" && "$path" == "$HOME" ]]; then
    printf '~\n'
  elif [[ -n "${HOME:-}" && "$path" == "$HOME/"* ]]; then
    printf '~/%s\n' "${path#"$HOME"/}"
  else
    printf '%s\n' "$path"
  fi
}

ellipsize_middle() {
  local text="$1" max="${2:-40}"
  local head_len tail_len

  if ((max <= 3 || ${#text} <= max)); then
    printf '%s\n' "$text"
    return 0
  fi

  head_len=$(((max - 3) / 2))
  tail_len=$((max - 3 - head_len))
  printf '%s...%s\n' "${text:0:head_len}" "${text: -tail_len}"
}

path_display_name() {
  local path="$1"
  local base parent grandparent worktree_id

  [[ -n "$path" ]] || return 0

  base="$(basename -- "$path")"
  parent="$(basename -- "$(dirname -- "$path")")"
  grandparent="$(basename -- "$(dirname -- "$(dirname -- "$path")")")"

  if [[ "$parent" == ".worktrees" || "$parent" == "worktrees" ]]; then
    worktree_id="$(ellipsize_middle "$base" 12)"
    printf '%s [wt %s]\n' "$grandparent" "$worktree_id"
    return 0
  fi

  if [[ -n "$base" && "$base" != "/" && "$base" != "." ]]; then
    printf '%s\n' "$base"
    return 0
  fi

  abbreviate_home_path "$path"
}

path_display_hint() {
  local path="$1" max="${2:-44}"
  local short

  [[ -n "$path" ]] || return 0
  short="$(abbreviate_home_path "$path")"
  ellipsize_middle "$short" "$max"
}

path_workspace_group() {
  local path="$1" normalized dir

  [[ -n "$path" ]] || return 0
  normalized="$path"

  case "$normalized" in
    *"/.worktrees/"*)
      normalized="${normalized%/.worktrees/*}"
      ;;
    *"/worktrees/"*)
      normalized="${normalized%/worktrees/*}"
      ;;
  esac

  if [[ -n "${HOME:-}" && "$normalized" == "$HOME" ]]; then
    printf '~\n'
    return 0
  fi

  dir="$(dirname -- "$normalized")"
  if [[ -n "${HOME:-}" && "$dir" == "$HOME" ]]; then
    printf '~\n'
    return 0
  fi

  abbreviate_home_path "$dir"
}

row_style_ansi_enabled() {
  [[ "${CLAUDE_CLEANER_ROW_STYLE:-plain}" == "ansi" ]]
}

styled_badge() {
  local color="$1" text="$2"
  if row_style_ansi_enabled; then
    printf '%b%s%b' "$color" "$text" "$RST"
  else
    printf '%s' "$text"
  fi
}

project_status_badge() {
  local pinned="$1" reclaimable_bytes="${2:-0}"

  if [[ "$pinned" == "PIN" || "$pinned" == "true" || "$pinned" == "1" ]]; then
    styled_badge "$YEL" "PIN "
  elif [[ "$reclaimable_bytes" =~ ^[0-9]+$ ]] && ((reclaimable_bytes > 0)); then
    styled_badge "$RED" "REC "
  else
    styled_badge "$GRN" "KEEP"
  fi
}

session_status_badge() {
  local pinned="$1" recommended="$2"

  if [[ "$pinned" == "true" || "$pinned" == "1" || "$pinned" == "PIN" ]]; then
    styled_badge "$YEL" "PIN "
  elif [[ "$recommended" == "true" || "$recommended" == "1" || "$recommended" == "REC" ]]; then
    styled_badge "$RED" "REC "
  else
    styled_badge "$DIM" "KEEP"
  fi
}

candidate_type_badge() {
  local type="$1"

  case "$type" in
    project) styled_badge "$YEL" "PROJ" ;;
    session) styled_badge "$RED" "SESS" ;;
    artifact) styled_badge "$BLU" "ART " ;;
    *) styled_badge "$DIM" "ITEM" ;;
  esac
}

jsonl_first_cwd() {
  local path="$1"
  [[ -f "$path" ]] || return 0

  awk 'index($0, "\"cwd\"") { print; exit }' "$path" 2>/dev/null \
    | jq -Rr 'fromjson? | .cwd // empty' 2>/dev/null \
    | head -n 1
}

now_epoch() {
  date +%s
}

format_epoch() {
  local epoch="${1:-0}"
  date -d "@${epoch}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "1970-01-01 00:00:00"
}

stat_mtime() {
  stat -c %Y "$1" 2>/dev/null || echo 0
}

stat_size() {
  stat -c %s "$1" 2>/dev/null || echo 0
}

path_size_bytes() {
  [[ -e "$1" ]] || {
    echo 0
    return 0
  }
  du -sb "$1" 2>/dev/null | awk '{print $1}'
}

sum_paths_bytes() {
  local total=0 path size
  for path in "$@"; do
    [[ -e "$path" ]] || continue
    size="$(path_size_bytes "$path")"
    [[ "$size" =~ ^[0-9]+$ ]] || size=0
    total=$((total + size))
  done
  echo "$total"
}

max_epoch_from_paths() {
  local max=0 path epoch
  for path in "$@"; do
    [[ -e "$path" ]] || continue
    epoch="$(stat_mtime "$path")"
    [[ "$epoch" =~ ^[0-9]+$ ]] || epoch=0
    if ((epoch > max)); then
      max="$epoch"
    fi
  done
  echo "$max"
}

age_days_from_epoch() {
  local epoch="${1:-0}"
  local now
  now="$(now_epoch)"
  if ((epoch <= 0 || now <= epoch)); then
    echo 0
  else
    echo $(((now - epoch) / 86400))
  fi
}

ensure_dir() {
  mkdir -p "$1"
}

is_positive_int() {
  [[ "${1:-}" =~ ^[0-9]+$ ]]
}

require_positive_int() {
  local label="$1" value="$2"
  is_positive_int "$value" || die "$label must be a non-negative integer"
}

json_array_from_paths() {
  if (($# == 0)); then
    echo '[]'
    return 0
  fi
  printf '%s\n' "$@" | jq -R . | jq -s .
}

normalize_unique_paths() {
  local -a input=("$@")
  local -A seen=()
  local -a uniq=()
  local path

  for path in "${input[@]}"; do
    [[ -n "$path" ]] || continue
    [[ -e "$path" ]] || continue
    path="$(realpath_safe "$path")"
    [[ -n "${seen[$path]+x}" ]] && continue
    seen["$path"]=1
    uniq+=("$path")
  done

  if ((${#uniq[@]} == 0)); then
    return 0
  fi

  printf '%s\n' "${uniq[@]}" \
    | awk '{ print length($0), $0 }' \
    | sort -n \
    | cut -d' ' -f2- \
    | awk '
      {
        keep = 1
        for (i = 1; i <= count; i++) {
          prefix = kept[i]
          if ($0 == prefix || index($0, prefix "/") == 1) {
            keep = 0
            break
          }
        }
        if (keep) {
          count++
          kept[count] = $0
          print $0
        }
      }
    '
}
