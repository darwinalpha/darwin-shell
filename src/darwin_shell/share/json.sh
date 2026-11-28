#!/usr/bin/env bash
# darwin-shell json: jq-backed JSON reading and atomic writing.
# The jq dependency is resolved at call time through core::tool, so sourcing
# this module has no side effects and a missing jq is a reportable status.

# Dependencies sit below this module. Load them before the guard so a failed
# dependency is retryable on the next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_json_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_json_self%/*}/i18n.sh" || return $?
    unset _dsh_private_json_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_json_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_json_self%/*}/core.sh" || return $?
    unset _dsh_private_json_self
  fi
fi
if ! declare -F dsh::file::atomic_write >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use file || return $?
  else
    _dsh_private_json_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_json_self%/*}/file.sh" || return $?
    unset _dsh_private_json_self
  fi
fi

if [[ -n "${_dsh_private_json_sourced:-}" ]]; then
  return 0
fi
_dsh_private_json_sourced=1
readonly _dsh_private_json_sourced

_dsh_private_json_help() {
  case "${1:-}" in
    valid)
      dsh::i18n::t 'Usage: dsh::json::valid <file>'
      printf '\n'
      dsh::i18n::t 'Return 0 when <file> contains valid JSON, 2 when missing.'
      ;;
    exists)
      dsh::i18n::t 'Usage: dsh::json::exists <file>'
      printf '\n'
      dsh::i18n::t 'Return 0 when <file> exists and is non-empty. No jq dependency.'
      ;;
    get)
      dsh::i18n::t 'Usage: dsh::json::get <file> <filter> [--default V]'
      printf '\n'
      dsh::i18n::t 'Print a jq -r result; empty or null results fall back to --default.'
      ;;
    get_raw)
      dsh::i18n::t 'Usage: dsh::json::get_raw <file> <filter>'
      printf '\n'
      dsh::i18n::t 'Print the raw jq result, preserving JSON types.'
      ;;
    set)
      dsh::i18n::t 'Usage: dsh::json::set <file> <filter> [--arg K=V] [--argjson K=V]...'
      printf '\n'
      dsh::i18n::t 'Apply a jq filter and atomically replace <file> with the result.'
      ;;
    *)
      dsh::i18n::t 'dsh::json: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

# Public: print the resolved jq command. Missing jq is a transient status,
# not a load-time fatal, so callers can degrade gracefully.
dsh::json::jq() {
  if [[ "${1:-}" == "--help" ]]; then
    dsh::i18n::t 'Usage: dsh::json::jq'
    printf '\n'
    dsh::i18n::t 'Print the jq command selected by core::tool.'
    return 0
  fi
  dsh::core::tool jq
}

# Public: validate a JSON file with jq empty.
dsh::json::valid() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_json_help valid
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: missing argument' valid
    return $?
  fi
  local file="$1" jq_bin
  if [[ ! -f "$file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: file not found: %2$s' valid "$file"
    return $?
  fi
  jq_bin="$(dsh::json::jq)" || return $?
  if ! "$jq_bin" empty "$file" >/dev/null 2>&1; then
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::json::%1$s: invalid JSON: %2$s' valid "$file"
    return $?
  fi
  return 0
}

# Public: test that a file exists and is non-empty. Pure bash, no jq needed.
dsh::json::exists() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_json_help exists
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: missing argument' exists
    return $?
  fi
  [[ -s "$1" ]]
}

# Public: read a jq -r result. The filter is executed as-is: unlike the old
# "// empty" injection, a legitimate false is preserved. Empty output or the
# literal null falls back to --default.
dsh::json::get() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_json_help get
    return $?
  fi
  if (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: missing argument' get
    return $?
  fi
  local file="$1" filter="$2" default='' has_default=0
  shift 2
  while (( $# )); do
    case "$1" in
      --default)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::get: --default requires a value'
          return $?
        fi
        default="$2"
        has_default=1
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: unknown option: %2$s' get "$1"
        return $?
        ;;
    esac
  done

  if [[ ! -f "$file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: file not found: %2$s' get "$file"
    return $?
  fi
  local jq_bin out
  jq_bin="$(dsh::json::jq)" || return $?
  if ! out="$("$jq_bin" -r "$filter" "$file" 2>/dev/null)"; then
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::json::%1$s: jq failed for: %2$s' get "$file"
    return $?
  fi
  if [[ -z "$out" || "$out" == null ]]; then
    if (( has_default )); then
      out="$default"
    fi
  fi
  printf '%s\n' "$out"
}

# Public: read the raw jq result, keeping JSON types and quoting.
dsh::json::get_raw() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_json_help get_raw
    return $?
  fi
  if (( $# != 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: expected <file> <filter>' get_raw
    return $?
  fi
  local file="$1" filter="$2" jq_bin out
  if [[ ! -f "$file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: file not found: %2$s' get_raw "$file"
    return $?
  fi
  jq_bin="$(dsh::json::jq)" || return $?
  if ! out="$("$jq_bin" "$filter" "$file" 2>/dev/null)"; then
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::json::%1$s: jq failed for: %2$s' get_raw "$file"
    return $?
  fi
  printf '%s\n' "$out"
}

# Public: apply a jq filter and atomically replace <file>. Values are passed
# as --arg/--argjson pairs so they are never interpolated into the filter.
# jq must succeed and produce a non-empty document before any write happens.
dsh::json::set() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_json_help set
    return $?
  fi
  if (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::set: expected <file> <filter> [options]'
    return $?
  fi
  local file="$1" filter="$2" spec name value
  shift 2
  local -a jq_extra=()
  while (( $# )); do
    case "$1" in
      --arg|--argjson)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::set: %1$s requires K=V' "$1"
          return $?
        fi
        spec="$2"
        if [[ "$spec" != *=* ]]; then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::set: %1$s requires K=V' "$1"
          return $?
        fi
        name="${spec%%=*}"
        value="${spec#*=}"
        if [[ ! "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::set: invalid argument name: %1$s' "$name"
          return $?
        fi
        jq_extra+=("$1" "$name" "$value")
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: unknown option: %2$s' set "$1"
        return $?
        ;;
    esac
  done

  if [[ ! -f "$file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::json::%1$s: file not found: %2$s' set "$file"
    return $?
  fi
  local jq_bin rendered
  jq_bin="$(dsh::json::jq)" || return $?
  if ! rendered="$("$jq_bin" "${jq_extra[@]}" "$filter" "$file" 2>/dev/null)"; then
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::json::%1$s: jq failed for: %2$s' set "$file"
    return $?
  fi
  if [[ -z "$rendered" ]]; then
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::json::set: filter produced no output'
    return $?
  fi
  if ! printf '%s\n' "$rendered" | dsh::file::atomic_write "$file"; then
    return $?
  fi
  return 0
}
