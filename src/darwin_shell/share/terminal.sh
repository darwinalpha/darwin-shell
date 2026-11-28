#!/usr/bin/env bash
# darwin-shell terminal: color policy, ANSI sequences and single-line output.
# It owns no timestamps, log levels or files; log.sh owns those. It also never
# exits on behalf of the caller.

# i18n is the only dependency and sits below this module. Load it before the
# guard so a failed dependency is retryable on the next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_terminal_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_terminal_self%/*}/i18n.sh" || return $?
    unset _dsh_private_terminal_self
  fi
fi

if [[ -n "${_dsh_private_terminal_sourced:-}" ]]; then
  return 0
fi
_dsh_private_terminal_sourced=1
readonly _dsh_private_terminal_sourced

# auto: respect NO_COLOR and TTY. always/never: explicit overrides, and per
# no-color.org an explicit preference may override NO_COLOR.
: "${DARWIN_SH_COLOR:=auto}"

_dsh_private_terminal_code=''
_dsh_private_terminal_invalid_color_warned=''

_dsh_private_terminal_usage_code() {
  printf '%s' "${DSH_RC_USAGE:-2}"
}

_dsh_private_terminal_help() {
  case "${1:-}" in
    enabled)
      dsh::i18n::t 'Usage: dsh::terminal::enabled [stdout|stderr]'
      printf '\n'
      dsh::i18n::t 'Return 0 when color is enabled for the given stream (default stderr).'
      ;;
    code)
      dsh::i18n::t 'Usage: dsh::terminal::code <name> [stdout|stderr]'
      printf '\n'
      dsh::i18n::t 'Print the ANSI sequence for <name>, or nothing when color is disabled.'
      dsh::i18n::t 'Names: reset red green yellow cyan bold dim none.'
      ;;
    line)
      dsh::i18n::t 'Usage: dsh::terminal::line <stdout|stderr> <color|none> <text...>'
      printf '\n'
      dsh::i18n::t 'Write one diagnostic line to the chosen stream, styled when color is enabled.'
      ;;
    info|warn|error)
      dsh::i18n::t 'Usage: dsh::terminal::%1$s <text...>' "$1"
      printf '\n'
      dsh::i18n::t 'Write a styled diagnostic to stderr; never exits.'
      ;;
    *)
      dsh::i18n::t 'dsh::terminal: no help for %1$s' "${1:-<empty>}" >&2
      return "$(_dsh_private_terminal_usage_code)"
      ;;
  esac
}

_dsh_private_terminal_valid_stream() {
  [[ "${1:-}" == "stdout" || "${1:-}" == "stderr" ]]
}

# Policy only: TTY is checked separately by dsh::terminal::enabled.
_dsh_private_terminal_policy_allows() {
  case "${DARWIN_SH_COLOR:-auto}" in
    always)
      return 0
      ;;
    never)
      return 1
      ;;
    auto|'')
      [[ -n "${NO_COLOR:-}" ]] && return 1
      return 0
      ;;
    *)
      if [[ -z "$_dsh_private_terminal_invalid_color_warned" ]]; then
        _dsh_private_terminal_invalid_color_warned=1
        dsh::i18n::t 'dsh::terminal: invalid DARWIN_SH_COLOR: %1$s; using auto' \
          "${DARWIN_SH_COLOR}" >&2
      fi
      [[ -n "${NO_COLOR:-}" ]] && return 1
      return 0
      ;;
  esac
}

# Set _dsh_private_terminal_code for one logical color name.
_dsh_private_terminal_raw_code() {
  case "${1:-}" in
    reset) _dsh_private_terminal_code=$'\033[0m' ;;
    red) _dsh_private_terminal_code=$'\033[0;31m' ;;
    green) _dsh_private_terminal_code=$'\033[0;32m' ;;
    yellow) _dsh_private_terminal_code=$'\033[0;33m' ;;
    cyan) _dsh_private_terminal_code=$'\033[0;36m' ;;
    bold) _dsh_private_terminal_code=$'\033[1m' ;;
    dim) _dsh_private_terminal_code=$'\033[2m' ;;
    none) _dsh_private_terminal_code='' ;;
    *) return 2 ;;
  esac
  return 0
}

# Assign prefix/suffix without a subshell, so warning state is preserved.
_dsh_private_terminal_codes() {
  local stream="$1" color="$2" prefix_var="$3" suffix_var="$4"
  printf -v "$prefix_var" '%s' ''
  printf -v "$suffix_var" '%s' ''
  # Validate the color even when color is disabled, so bad input is never
  # silently accepted just because the current stream is a pipe.
  _dsh_private_terminal_raw_code "$color" || return 2
  if ! dsh::terminal::enabled "$stream"; then
    return 0
  fi
  printf -v "$prefix_var" '%s' "$_dsh_private_terminal_code"
  # "none" explicitly asks for no styling; do not emit a stray reset.
  [[ "$color" == "none" ]] && return 0
  _dsh_private_terminal_raw_code reset
  printf -v "$suffix_var" '%s' "$_dsh_private_terminal_code"
  return 0
}

# Public: probe whether color is active for a stream. No output.
dsh::terminal::enabled() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_terminal_help enabled
    return $?
  fi
  local stream="${1:-stderr}"
  if ! _dsh_private_terminal_valid_stream "$stream"; then
    dsh::i18n::t 'dsh::terminal: invalid stream: %1$s' "$stream" >&2
    return "$(_dsh_private_terminal_usage_code)"
  fi
  _dsh_private_terminal_policy_allows || return 1
  [[ "${DARWIN_SH_COLOR:-auto}" == "always" ]] && return 0
  if [[ "$stream" == "stdout" ]]; then
    [[ -t 1 ]]
  else
    [[ -t 2 ]]
  fi
}

# Public: print one ANSI sequence, or nothing when color is inactive.
dsh::terminal::code() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_terminal_help code
    return $?
  fi
  if (( $# < 1 )); then
    dsh::i18n::t 'dsh::terminal::code: name required' >&2
    return "$(_dsh_private_terminal_usage_code)"
  fi
  local name="$1" stream="${2:-stderr}"
  if ! _dsh_private_terminal_valid_stream "$stream"; then
    dsh::i18n::t 'dsh::terminal: invalid stream: %1$s' "$stream" >&2
    return "$(_dsh_private_terminal_usage_code)"
  fi
  if ! _dsh_private_terminal_raw_code "$name"; then
    dsh::i18n::t 'dsh::terminal: invalid color: %1$s' "$name" >&2
    return "$(_dsh_private_terminal_usage_code)"
  fi
  if dsh::terminal::enabled "$stream"; then
    printf '%s' "$_dsh_private_terminal_code"
  fi
  return 0
}

# Public: write one styled diagnostic line. printf is used instead of echo -e
# so backslashes in caller data are never reinterpreted.
dsh::terminal::line() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_terminal_help line
    return $?
  fi
  if (( $# < 2 )); then
    dsh::i18n::t 'dsh::terminal::line: stream and color required' >&2
    return "$(_dsh_private_terminal_usage_code)"
  fi
  local stream="$1" color="$2" prefix suffix
  shift 2
  if ! _dsh_private_terminal_valid_stream "$stream"; then
    dsh::i18n::t 'dsh::terminal: invalid stream: %1$s' "$stream" >&2
    return "$(_dsh_private_terminal_usage_code)"
  fi
  if ! _dsh_private_terminal_codes "$stream" "$color" prefix suffix; then
    dsh::i18n::t 'dsh::terminal: invalid color: %1$s' "$color" >&2
    return "$(_dsh_private_terminal_usage_code)"
  fi
  if [[ "$stream" == "stdout" ]]; then
    printf '%s%s%s\n' "$prefix" "$*" "$suffix"
  else
    printf '%s%s%s\n' "$prefix" "$*" "$suffix" >&2
  fi
  return 0
}

# Public: convenience wrappers. All diagnostics go to stderr by convention.
dsh::terminal::info() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_terminal_help info
    return $?
  fi
  dsh::terminal::line stderr green "$@"
}

dsh::terminal::warn() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_terminal_help warn
    return $?
  fi
  dsh::terminal::line stderr yellow "$@"
}

dsh::terminal::error() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_terminal_help error
    return $?
  fi
  dsh::terminal::line stderr red "$@"
}
