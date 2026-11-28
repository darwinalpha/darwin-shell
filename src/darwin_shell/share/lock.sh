#!/usr/bin/env bash
# darwin-shell lock: process-exclusive locks built on flock.
# A lock lives on the opened inode, not on its path: deleting a lock file
# while somebody holds it silently breaks mutual exclusion. This module never
# removes lock files during acquire/release; only prune_stale may do that,
# and only after an explicit flock probe with no concurrent holders.
# Public functions never exit, install a trap or change shell options.

# Dependencies sit below the guard so a failed dependency is retryable on the
# next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_lock_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_lock_self%/*}/i18n.sh" || return $?
    unset _dsh_private_lock_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_lock_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_lock_self%/*}/core.sh" || return $?
    unset _dsh_private_lock_self
  fi
fi

if [[ -n "${_dsh_private_lock_sourced:-}" ]]; then
  return 0
fi
_dsh_private_lock_sourced=1
readonly _dsh_private_lock_sourced

# Fds handed out by acquire, tracked so release --all can close them.
declare -ga _dsh_private_lock_fds=()
_dsh_private_lock_opt_dir=''
_dsh_private_lock_opt_timeout=0
_dsh_private_lock_opt_into=''
declare -ga _dsh_private_lock_remaining=()

_dsh_private_lock_help() {
  case "${1:-}" in
    acquire)
      dsh::i18n::t 'Usage: dsh::lock::acquire <name> [--dir DIR] [--timeout SEC] [--into VAR]'
      printf '\n'
      dsh::i18n::t 'Acquire an exclusive lock; return 7 when another process holds it.'
      ;;
    release)
      dsh::i18n::t 'Usage: dsh::lock::release <fd>|--all'
      printf '\n'
      dsh::i18n::t 'Close a lock fd; --all closes every fd acquired by this module.'
      ;;
    with_lock)
      dsh::i18n::t 'Usage: dsh::lock::with_lock <name> [--dir DIR] [--timeout SEC] -- <cmd> [args...]'
      printf '\n'
      dsh::i18n::t 'Run <cmd> under the lock, then release it even when the command fails.'
      ;;
    prune_stale)
      dsh::i18n::t 'Usage: dsh::lock::prune_stale [days] [--dir DIR] [--dry-run]'
      printf '\n'
      dsh::i18n::t 'Remove old lock files after a flock probe; run only with no concurrent holders.'
      ;;
    *)
      dsh::i18n::t 'dsh::lock: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

# Parse the options shared by acquire and with_lock. Results land in private
# module variables; -- ends option parsing and keeps the rest verbatim.
_dsh_private_lock_parse_opts() {
  _dsh_private_lock_opt_dir=''
  _dsh_private_lock_opt_timeout=0
  _dsh_private_lock_opt_into=''
  _dsh_private_lock_remaining=()
  while (( $# )); do
    case "$1" in
      --dir)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock: --dir requires a value'
          return $?
        fi
        _dsh_private_lock_opt_dir="$2"
        shift 2
        ;;
      --timeout)
        if (( $# < 2 )) || [[ ! "$2" =~ ^[0-9]+$ ]]; then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock: --timeout requires a non-negative integer: %1$s' "${2:-}"
          return $?
        fi
        _dsh_private_lock_opt_timeout="$2"
        shift 2
        ;;
      --into)
        if (( $# < 2 )) || [[ ! "$2" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock: --into requires a safe variable name: %1$s' "${2:-}"
          return $?
        fi
        case "$2" in
          BASH_ENV|ENV|IFS|PATH|PS4|SHELLOPTS|_dsh_private_lock_*)
            dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock: --into requires a safe variable name: %1$s' "$2"
            return $?
            ;;
        esac
        _dsh_private_lock_opt_into="$2"
        shift 2
        ;;
      --)
        shift
        _dsh_private_lock_remaining=("$@")
        return 0
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  return 0
}

_dsh_private_lock_dir() {
  local dir="${_dsh_private_lock_opt_dir:-${DARWIN_SH_LOCK_DIR:-${TMPDIR:-/tmp}/darwin-shell-locks}}"
  dir="${dir%/}"
  [[ -n "$dir" ]] || dir='/'
  printf '%s\n' "$dir"
}

_dsh_private_lock_best_effort() {
  case "${DARWIN_SH_LOCK_BEST_EFFORT:-0}" in
    1|true|TRUE|yes|YES|on|ON) return 0 ;;
    *) return 1 ;;
  esac
}

# Return 0 when the caller opted into degraded operation. Strict mode (the
# default) returns 1 so the caller reports the failure instead of pretending
# mutual exclusion still works.
_dsh_private_lock_degrade() {
  local key="$1" msgid="$2"
  shift 2
  if _dsh_private_lock_best_effort; then
    dsh::core::warn_once "$key" "$msgid" "$@"
    return 0
  fi
  return 1
}

_dsh_private_lock_resolve_flock() {
  local bin
  if ! bin="$(dsh::core::tool flock 2>/dev/null)"; then
    if _dsh_private_lock_degrade 'lock-no-flock' \
        'dsh::lock: flock is unavailable; mutual exclusion disabled'; then
      printf '%s\n' ''
      return 0
    fi
    dsh::core::fail "$DSH_RC_TRANSIENT" 'dsh::lock: flock is unavailable; mutual exclusion disabled'
    return $?
  fi
  printf '%s\n' "$bin"
}

# Public: acquire an exclusive lock. The fd stays open in the caller's shell
# until release; the kernel releases it automatically when the process exits.
# 0 = acquired, 7 = busy, 124 = timeout, 3 = flock unavailable (strict mode),
# 2 = invalid arguments.
dsh::lock::acquire() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_lock_help acquire
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::acquire: missing <name>'
    return $?
  fi
  local name="$1"
  shift
  if [[ ! "$name" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::acquire: invalid name: %1$s' "$name"
    return $?
  fi
  _dsh_private_lock_parse_opts "$@" || return $?

  local flock_bin dir
  flock_bin="$(_dsh_private_lock_resolve_flock)" || return $?
  if [[ -z "$flock_bin" ]]; then
    return 0
  fi
  dir="$(_dsh_private_lock_dir)" || return $?

  if [[ ! -d "$dir" ]] && ! mkdir -p -- "$dir" 2>/dev/null; then
    if _dsh_private_lock_degrade 'lock-dir' \
        'dsh::lock: cannot create lock directory: %1$s' "$dir"; then
      return 0
    fi
    dsh::core::fail "$DSH_RC_TRANSIENT" 'dsh::lock: cannot create lock directory: %1$s' "$dir"
    return $?
  fi
  if [[ ! -w "$dir" ]]; then
    if _dsh_private_lock_degrade 'lock-dir' \
        'dsh::lock: lock directory is not writable: %1$s' "$dir"; then
      return 0
    fi
    dsh::core::fail "$DSH_RC_TRANSIENT" 'dsh::lock: lock directory is not writable: %1$s' "$dir"
    return $?
  fi

  local lock_file="$dir/${name}.lock"
  # Private-prefixed name: --into rejects this prefix, so a nameref can never
  # resolve back to this local variable and shadow the caller's target.
  local _dsh_private_lock_fd=''
  if ! exec {_dsh_private_lock_fd}>"$lock_file" 2>/dev/null; then
    if _dsh_private_lock_degrade 'lock-open' \
        'dsh::lock: cannot open lock file: %1$s' "$lock_file"; then
      return 0
    fi
    dsh::core::fail "$DSH_RC_TRANSIENT" 'dsh::lock: cannot open lock file: %1$s' "$lock_file"
    return $?
  fi

  local -a args=()
  if (( _dsh_private_lock_opt_timeout > 0 )); then
    args=(-w "$_dsh_private_lock_opt_timeout" "$_dsh_private_lock_fd")
  else
    args=(-n "$_dsh_private_lock_fd")
  fi
  # Capture $? from the command itself: an `if` without else reports 0 when
  # its condition fails, which would turn EWOULDBLOCK into a transient error.
  "$flock_bin" "${args[@]}"
  local rc=$?
  if (( rc == 0 )); then
    _dsh_private_lock_fds+=("$_dsh_private_lock_fd")
    if [[ -n "$_dsh_private_lock_opt_into" ]]; then
      local -n _dsh_private_lock_ref="$_dsh_private_lock_opt_into"
      _dsh_private_lock_ref="$_dsh_private_lock_fd"
    fi
    return 0
  fi

  exec {_dsh_private_lock_fd}>&- 2>/dev/null || true
  if (( rc == 1 )); then
    if (( _dsh_private_lock_opt_timeout > 0 )); then
      dsh::core::fail "$DSH_RC_TIMEOUT" 'dsh::lock::acquire: timed out waiting for: %1$s' "$name"
    else
      dsh::core::fail "$DSH_RC_LOCK_BUSY" 'dsh::lock::acquire: already held by another process: %1$s' "$name"
    fi
  else
    dsh::core::fail "$DSH_RC_TRANSIENT" 'dsh::lock: flock failed for: %1$s' "$name"
  fi
  return $?
}

# Public: close a lock fd. Closing an already-closed fd is harmless.
dsh::lock::release() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_lock_help release
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::release: expected <fd> or --all'
    return $?
  fi
  local fd="$1" item
  local -a kept=()
  if [[ "$fd" == "--all" ]]; then
    for item in "${_dsh_private_lock_fds[@]}"; do
      exec {item}>&- 2>/dev/null || true
    done
    _dsh_private_lock_fds=()
    return 0
  fi
  if [[ ! "$fd" =~ ^[0-9]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::release: invalid fd: %1$s' "$fd"
    return $?
  fi
  exec {fd}>&- 2>/dev/null || true
  for item in "${_dsh_private_lock_fds[@]}"; do
    [[ "$item" == "$fd" ]] || kept+=("$item")
  done
  _dsh_private_lock_fds=("${kept[@]}")
  return 0
}

# Public: run a command under a lock and always release afterwards.
# The command's own status becomes this function's status.
dsh::lock::with_lock() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_lock_help with_lock
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::with_lock: missing <name>'
    return $?
  fi
  local name="$1"
  shift
  if [[ ! "$name" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::acquire: invalid name: %1$s' "$name"
    return $?
  fi

  local -a acquire_args=()
  while (( $# )); do
    case "$1" in
      --dir|--timeout)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock: %1$s requires a value' "$1"
          return $?
        fi
        acquire_args+=("$1" "$2")
        shift 2
        ;;
      --into)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::with_lock: --into is not supported'
        return $?
        ;;
      --)
        shift
        break
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if (( $# == 0 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::with_lock: missing command after --'
    return $?
  fi
  local -a command=("$@")

  local fd=''
  dsh::lock::acquire "$name" "${acquire_args[@]}" --into fd || return $?
  local rc=0
  "${command[@]}" || rc=$?
  dsh::lock::release "$fd" || true
  return "$rc"
}

# Public: remove lock files older than <days> (default 7) after checking
# with flock -n that nobody holds them. The probe/remove pair is not atomic:
# run this only when no concurrent holders exist. Dry-run prints candidates.
dsh::lock::prune_stale() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_lock_help prune_stale
    return $?
  fi
  local days=7
  if (( $# > 0 )) && [[ "$1" =~ ^[0-9]+$ ]]; then
    days="$1"
    shift
  fi
  local dry=0 dir_override=''
  while (( $# )); do
    case "$1" in
      --dry-run)
        dry=1
        shift
        ;;
      --dir)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::prune_stale: --dir requires a value'
          return $?
        fi
        dir_override="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::lock::prune_stale: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  local flock_bin
  flock_bin="$(_dsh_private_lock_resolve_flock)" || return $?
  if [[ -z "$flock_bin" ]]; then
    return 0
  fi
  _dsh_private_lock_opt_dir="$dir_override"
  local dir
  dir="$(_dsh_private_lock_dir)" || return $?
  if [[ ! -d "$dir" ]]; then
    printf '%s\n' 0
    return 0
  fi

  local -a entries=()
  local entry
  while IFS= read -r -d '' entry; do
    entries+=("$entry")
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -type f -name '*.lock' -mtime "+$days" -print0 2>/dev/null)

  if (( dry )) || dsh::core::dry_run; then
    for entry in "${entries[@]}"; do
      printf '%s\n' "$entry"
    done
    return 0
  fi

  local removed=0
  for entry in "${entries[@]}"; do
    if "$flock_bin" -n "$entry" true 2>/dev/null; then
      if rm -f -- "$entry" 2>/dev/null; then
        removed=$((removed + 1))
      fi
    fi
  done
  printf '%s\n' "$removed"
}
