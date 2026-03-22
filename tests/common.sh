#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

fail() {
  printf 'test failed: %s\n' "$*" >&2
  exit 1
}

assert_exists() {
  [[ -e "$1" ]] || fail "expected path to exist: $1"
}

assert_missing() {
  [[ ! -e "$1" ]] || fail "expected path to be missing: $1"
}

assert_file_contains() {
  local path="$1" pattern="$2"
  grep -F "$pattern" "$path" >/dev/null 2>&1 || fail "expected '$pattern' in $path"
}

assert_command_fails() {
  if "$@"; then
    fail "expected command to fail: $*"
  fi
}

make_file() {
  local path="$1" content="$2"
  mkdir -p "$(dirname -- "$path")"
  printf '%s\n' "$content" >"$path"
}

set_age() {
  local age="$1"
  shift
  touch -d "$age" "$@"
}
