#!/usr/bin/env bash
# darwin-shell log: leveled text logging with an optional file sink.
# Sourcing is side-effect free: directories and files are created lazily on
# the first log call. Colors and TTY policy belong to terminal.sh.

# Dependencies sit below this module. Load them before the guard so a failed
# dependency is retryable on the next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_log_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_log_self%/*}/i18n.sh" || return $?
    unset _dsh_private_log_self
  fi
fi
if ! declare -F dsh::terminal::code >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use terminal || return $?
  else
    _dsh_private_log_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_log_self%/*}/terminal.sh" || return $?
    unset _dsh_private_log_self
  fi
fi

if [[ -n "${_dsh_private_log_sourced:-}" ]]; then
  return 0
fi
_dsh_private_log_sourced=1
readonly _dsh_private_log_sourced

readonly DSH_LOG_LEVEL_DEBUG=0
readonly DSH_LOG_LEVEL_INFO=1
readonly DSH_LOG_LEVEL_WARNING=2
readonly DSH_LOG_LEVEL_ERROR=3
readonly DSH_LOG_LEVEL_SILENT=4

_dsh_private_log_parsed_level=0
_dsh_private_log_level=1
_dsh_private_log_name='dsh'
_dsh_private_log_dir=''
_dsh_private_log_explicit_file=''
_dsh_private_log_resolved_file=''
_dsh_private_log_configured=0
_dsh_private_log_config_error=0
_dsh_private_log_resolved=0
_dsh_private_log_file_ready=0
_dsh_private_log_file_failed=0

_dsh_private_log_help() {
  case "${1:-}" in
    configure)
      dsh::i18n::t 'Usage: dsh::log::configure [--name N] [--dir D] [--file F] [--level L] [--stderr-only]'
      printf '\n'
      dsh::i18n::t 'Configure logging explicitly. Idempotent and creates no files.'
      dsh::i18n::t 'Level names: DEBUG INFO WARNING WARN ERROR SILENT, or 0-4.'
      ;;
    level|file)
      dsh::i18n::t 'Usage: dsh::log::%1$s' "$1"
      printf '\n'
      if [[ "$1" == "level" ]]; then
        dsh::i18n::t 'Print the current numeric log level.'
      else
        dsh::i18n::t 'Print the resolved log file path, or nothing for stderr-only logging.'
      fi
      ;;
    debug|info|warn|error)
      dsh::i18n::t 'Usage: dsh::log::%1$s <message...>' "$1"
      printf '\n'
      dsh::i18n::t 'Write one leveled line to the log file (if configured) and stderr.'
      ;;
    *)
      dsh::i18n::t 'dsh::log: no help for %1$s' "${1:-<empty>}" >&2
      return "${DSH_RC_USAGE:-2}"
      ;;
  esac
}

_dsh_private_log_fail_config() {
  _dsh_private_log_configured=1
  _dsh_private_log_config_error=1
  dsh::i18n::t "$@" >&2
  return 2
}

_dsh_private_log_parse_level() {
  case "${1^^}" in
    0|DEBUG) _dsh_private_log_parsed_level=0 ;;
    1|INFO) _dsh_private_log_parsed_level=1 ;;
    2|WARNING|WARN) _dsh_private_log_parsed_level=2 ;;
    3|ERROR) _dsh_private_log_parsed_level=3 ;;
    4|SILENT) _dsh_private_log_parsed_level=4 ;;
    *) return 2 ;;
  esac
  return 0
}

_dsh_private_log_ensure_configured() {
  if (( _dsh_private_log_configured == 0 )); then
    dsh::log::configure || return $?
  fi
  if (( _dsh_private_log_config_error != 0 )); then
    return 2
  fi
  return 0
}

_dsh_private_log_resolve_file() {
  local day
  (( _dsh_private_log_resolved == 1 )) && return 0
  if [[ -n "$_dsh_private_log_explicit_file" ]]; then
    _dsh_private_log_resolved_file="$_dsh_private_log_explicit_file"
  elif [[ -n "$_dsh_private_log_dir" ]]; then
    printf -v day '%(%Y%m%d)T' -1
    _dsh_private_log_resolved_file="${_dsh_private_log_dir%/}/${_dsh_private_log_name}_${day}_$$.log"
  else
    _dsh_private_log_resolved_file=''
  fi
  _dsh_private_log_resolved=1
  return 0
}

_dsh_private_log_write_file() {
  local line="$1" dir
  _dsh_private_log_resolve_file || return 0
  [[ -n "$_dsh_private_log_resolved_file" ]] || return 0
  (( _dsh_private_log_file_failed == 0 )) || return 0

  if (( _dsh_private_log_file_ready == 0 )); then
    dir="${_dsh_private_log_resolved_file%/*}"
    if ! mkdir -p "$dir" 2>/dev/null || ! : >>"$_dsh_private_log_resolved_file" 2>/dev/null; then
      _dsh_private_log_file_failed=1
      dsh::i18n::t 'dsh::log: cannot write log file %1$s; using stderr only' \
        "$_dsh_private_log_resolved_file" >&2
      return 0
    fi
    _dsh_private_log_file_ready=1
  fi

  if ! printf '%s\n' "$line" >>"$_dsh_private_log_resolved_file" 2>/dev/null; then
    _dsh_private_log_file_failed=1
    dsh::i18n::t 'dsh::log: cannot write log file %1$s; using stderr only' \
      "$_dsh_private_log_resolved_file" >&2
  fi
  return 0
}

_dsh_private_log_emit() {
  local level="$1" name="$2" color="$3"
  shift 3
  local ts level_code reset_code
  _dsh_private_log_ensure_configured || return $?
  (( _dsh_private_log_level <= level )) || return 0

  printf -v ts '%(%Y-%m-%d %H:%M:%S)T' -1
  _dsh_private_log_write_file "${ts} [${name}] ${_dsh_private_log_name}: $*"

  if dsh::terminal::enabled stderr; then
    level_code="$(dsh::terminal::code "$color" stderr)"
    reset_code="$(dsh::terminal::code reset stderr)"
    printf '%s [%s%s%s] %s: %s\n' \
      "$ts" "$level_code" "$name" "$reset_code" "$_dsh_private_log_name" "$*" >&2
  else
    printf '%s [%s] %s: %s\n' "$ts" "$name" "$_dsh_private_log_name" "$*" >&2
  fi
  return 0
}

# Public: explicit, idempotent configuration. No filesystem access here.
dsh::log::configure() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_log_help configure
    return $?
  fi
  local name="${DARWIN_SH_LOG_NAME:-dsh}"
  local dir="${DARWIN_SH_LOG_DIR:-}"
  local file="${DARWIN_SH_LOG_FILE:-}"
  local level="${DARWIN_SH_LOG_LEVEL:-INFO}"
  local stderr_only=0

  while (( $# )); do
    case "$1" in
      --name)
        if (( $# < 2 )); then
          _dsh_private_log_fail_config 'dsh::log: --name requires a value'
          return $?
        fi
        name="$2"
        shift 2
        ;;
      --name=*)
        name="${1#*=}"
        shift
        ;;
      --dir)
        if (( $# < 2 )); then
          _dsh_private_log_fail_config 'dsh::log: --dir requires a value'
          return $?
        fi
        dir="$2"
        shift 2
        ;;
      --dir=*)
        dir="${1#*=}"
        shift
        ;;
      --file)
        if (( $# < 2 )); then
          _dsh_private_log_fail_config 'dsh::log: --file requires a value'
          return $?
        fi
        file="$2"
        shift 2
        ;;
      --file=*)
        file="${1#*=}"
        shift
        ;;
      --level)
        if (( $# < 2 )); then
          _dsh_private_log_fail_config 'dsh::log: --level requires a value'
          return $?
        fi
        level="$2"
        shift 2
        ;;
      --level=*)
        level="${1#*=}"
        shift
        ;;
      --stderr-only)
        stderr_only=1
        shift
        ;;
      *)
        _dsh_private_log_fail_config 'dsh::log: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  if ! _dsh_private_log_parse_level "$level"; then
    _dsh_private_log_fail_config 'dsh::log: invalid level: %1$s' "$level"
    return $?
  fi

  _dsh_private_log_level="$_dsh_private_log_parsed_level"
  _dsh_private_log_name="$name"
  if (( stderr_only == 1 )); then
    dir=''
    file=''
  fi
  _dsh_private_log_dir="$dir"
  _dsh_private_log_explicit_file="$file"
  _dsh_private_log_resolved_file=''
  _dsh_private_log_resolved=0
  _dsh_private_log_file_ready=0
  _dsh_private_log_file_failed=0
  _dsh_private_log_configured=1
  _dsh_private_log_config_error=0
  return 0
}

# Public: print the current numeric level.
dsh::log::level() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_log_help level
    return $?
  fi
  _dsh_private_log_ensure_configured || return $?
  printf '%s\n' "$_dsh_private_log_level"
}

# Public: print the resolved log file path, or nothing in stderr-only mode.
dsh::log::file() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_log_help file
    return $?
  fi
  _dsh_private_log_ensure_configured || return $?
  _dsh_private_log_resolve_file || return $?
  printf '%s\n' "$_dsh_private_log_resolved_file"
}

# Public: leveled log writers. They never exit on behalf of the caller.
dsh::log::debug() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_log_help debug
    return $?
  fi
  _dsh_private_log_emit "$DSH_LOG_LEVEL_DEBUG" DEBUG cyan "$@"
}

dsh::log::info() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_log_help info
    return $?
  fi
  _dsh_private_log_emit "$DSH_LOG_LEVEL_INFO" INFO green "$@"
}

dsh::log::warn() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_log_help warn
    return $?
  fi
  _dsh_private_log_emit "$DSH_LOG_LEVEL_WARNING" WARNING yellow "$@"
}

dsh::log::error() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_log_help error
    return $?
  fi
  _dsh_private_log_emit "$DSH_LOG_LEVEL_ERROR" ERROR red "$@"
}
