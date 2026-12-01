#!/usr/bin/env bash
# darwin-shell queue: a file-backed job queue with lease/ack/fail semantics.
# Jobs are opaque payload files - this module never interprets their schema,
# validates business fields, or installs traps. It only moves files between
# four states so multiple producers and consumers can coordinate safely.
#
# Layout: <dir>/{pending,leased,done,failed}/<id>.json
#   push   : write payload atomically into pending
#   lease  : atomically move one pending job into leased, print/return its id
#   ack    : leased -> done
#   fail   : leased -> failed
#   count  : print per-state counts
#   prune  : remove old done/failed files (never pending/leased)

if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_queue_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_queue_self%/*}/i18n.sh" || return $?
    unset _dsh_private_queue_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_queue_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_queue_self%/*}/core.sh" || return $?
    unset _dsh_private_queue_self
  fi
fi
if ! declare -F dsh::file::atomic_write >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use file || return $?
  else
    _dsh_private_queue_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_queue_self%/*}/file.sh" || return $?
    unset _dsh_private_queue_self
  fi
fi

if [[ -n "${_dsh_private_queue_sourced:-}" ]]; then
  return 0
fi
_dsh_private_queue_sourced=1
readonly _dsh_private_queue_sourced

_dsh_private_queue_states=(pending leased done failed)

_dsh_private_queue_help() {
  case "${1:-}" in
    init)
      dsh::i18n::t 'Usage: dsh::queue::init <dir>'
      printf '\n'
      dsh::i18n::t 'Create the four state directories under <dir>.'
      ;;
    push)
      dsh::i18n::t 'Usage: dsh::queue::push <dir> <id> [payload_file]'
      printf '\n'
      dsh::i18n::t 'Atomically write payload (stdin or file) as pending/<id>.json.'
      ;;
    lease)
      dsh::i18n::t 'Usage: dsh::queue::lease <dir> [--into VAR]'
      printf '\n'
      dsh::i18n::t 'Atomically claim one pending job into leased; print/return its id.'
      ;;
    ack)
      dsh::i18n::t 'Usage: dsh::queue::ack <dir> <id>'
      printf '\n'
      dsh::i18n::t 'Move a leased job to done.'
      ;;
    fail)
      dsh::i18n::t 'Usage: dsh::queue::fail <dir> <id>'
      printf '\n'
      dsh::i18n::t 'Move a leased job to failed.'
      ;;
    count)
      dsh::i18n::t 'Usage: dsh::queue::count <dir> [state]'
      printf '\n'
      dsh::i18n::t 'Print counts as state=N lines, or a single state count.'
      ;;
    prune)
      dsh::i18n::t 'Usage: dsh::queue::prune <dir> [--age-days N]'
      printf '\n'
      dsh::i18n::t 'Remove done/failed jobs older than N days (default 7).'
      ;;
    *)
      dsh::i18n::t 'dsh::queue: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

# Job ids must be filesystem-safe single path components: no separators, no
# "..", no leading dot (hidden files are skipped by the glob anyway).
_dsh_private_queue_safe_id() {
  local id="${1:-}"
  [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
  [[ "$id" == *..* ]] && return 1
  return 0
}

_dsh_private_queue_valid_state() {
  local state="${1:-}" s
  for s in "${_dsh_private_queue_states[@]}"; do
    [[ "$state" == "$s" ]] && return 0
  done
  return 1
}

# Public: create the state directories. Idempotent.
dsh::queue::init() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_queue_help init
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::init: expected <dir>'
    return $?
  fi
  local dir="$1" state
  for state in "${_dsh_private_queue_states[@]}"; do
    mkdir -p -- "${dir}/${state}" || {
      dsh::core::fail "$DSH_RC_FAILURE" \
        'dsh::queue::init: cannot create state dir: %1$s' "${dir}/${state}"
      return $?
    }
  done
  return 0
}

# Public: atomically publish a job into pending. Payload comes from stdin or
# <payload_file>; it is stored verbatim. Existing ids are not overwritten
# (hard guard) so a duplicate push is a caller-visible error, not silent loss.
dsh::queue::push() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_queue_help push
    return $?
  fi
  if (( $# < 2 )) || (( $# > 3 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::push: expected <dir> <id> [payload_file]'
    return $?
  fi
  local dir="$1" id="$2" src="${3:-}"
  if ! _dsh_private_queue_safe_id "$id"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::push: invalid id: %1$s' "$id"
    return $?
  fi
  local target="${dir}/pending/${id}.json"
  [[ -e "$target" ]] && {
    dsh::core::fail "$DSH_RC_EXISTS" \
      'dsh::queue::push: job already exists: %1$s' "$id"
    return $?
  }
  if [[ -n "$src" ]]; then
    [[ -r "$src" ]] || {
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::queue::push: payload file unreadable: %1$s' "$src"
      return $?
    }
    cat -- "$src" | dsh::file::atomic_write "$target"
  else
    dsh::file::atomic_write "$target"
  fi
  return $?
}

# Public: claim one pending job via an atomic rename (safe with many consumers
# racing: only the producer of the successful mv owns the lease). Prints the
# id, or stores it in the named variable given by --into. Returns 1 when empty.
dsh::queue::lease() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_queue_help lease
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::lease: expected <dir>'
    return $?
  fi
  local dir="$1" into='' f id
  shift
  while (( $# )); do
    case "$1" in
      --into)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue: --into requires a value'
          return $?
        fi
        into="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" "dsh::queue: unknown option: $1"
        return $?
        ;;
    esac
  done
  if [[ -n "$into" ]] && ! _dsh_private_queue_safe_var "$into"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::queue: --into requires a safe variable name: %1$s' "$into"
    return $?
  fi
  for f in "${dir}/pending/"*.json; do
    [[ -f "$f" ]] || continue
    id="${f##*/}"; id="${id%.json}"
    if mv -f -- "$f" "${dir}/leased/${id}.json" 2>/dev/null; then
      if [[ -n "$into" ]]; then
        local -n _dsh_private_queue_ref="$into"
        _dsh_private_queue_ref="$id"
      else
        printf '%s\n' "$id"
      fi
      return 0
    fi
  done
  return 1
}

# Local safe-variable check, mirroring stats/lock to avoid a cross-module
# dependency for a private helper.
_dsh_private_queue_safe_var() {
  local name="${1:-}"
  [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  case "$name" in
    BASH_ENV|ENV|IFS|PATH|PS4|SHELLOPTS|SECONDS|_dsh_private_queue_*) return 1 ;;
  esac
  return 0
}

# Public: finalize a leased job as done / failed.
dsh::queue::_settle() {  # <dir> <id> <state>
  local dir="$1" id="$2" state="$3"
  if ! _dsh_private_queue_valid_state "$state"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue: invalid state: %1$s' "$state"
    return $?
  fi
  if ! _dsh_private_queue_safe_id "$id"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue: invalid id: %1$s' "$id"
    return $?
  fi
  local src="${dir}/leased/${id}.json" target="${dir}/${state}/${id}.json"
  [[ -f "$src" ]] || {
    dsh::core::fail "$DSH_RC_FAILURE" \
      'dsh::queue: no leased job: %1$s' "$id"
    return $?
  }
  mv -f -- "$src" "$target" || {
    dsh::core::fail "$DSH_RC_FAILURE" \
      'dsh::queue: cannot settle job: %1$s' "$id"
    return $?
  }
  return 0
}

dsh::queue::ack() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_queue_help ack
    return $?
  fi
  if (( $# != 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::ack: expected <dir> <id>'
    return $?
  fi
  dsh::queue::_settle "$1" "$2" done
  return $?
}

dsh::queue::fail() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_queue_help fail
    return $?
  fi
  if (( $# != 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::fail: expected <dir> <id>'
    return $?
  fi
  dsh::queue::_settle "$1" "$2" failed
  return $?
}

# Public: print "state=N" for all four states, or a bare count for one state.
dsh::queue::count() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_queue_help count
    return $?
  fi
  if (( $# < 1 )) || (( $# > 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::count: expected <dir> [state]'
    return $?
  fi
  local dir="$1" state="${2:-}" f n=0
  if [[ -n "$state" ]]; then
    if ! _dsh_private_queue_valid_state "$state"; then
      dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::count: invalid state: %1$s' "$state"
      return $?
    fi
    for f in "${dir}/${state}/"*.json; do
      [[ -f "$f" ]] && n=$((n + 1))
    done
    printf '%s\n' "$n"
    return 0
  fi
  for state in "${_dsh_private_queue_states[@]}"; do
    n=0
    for f in "${dir}/${state}/"*.json; do
      [[ -f "$f" ]] && n=$((n + 1))
    done
    printf '%s=%s\n' "$state" "$n"
  done
  return 0
}

# Public: prune terminal jobs older than N days. Never touches pending/leased
# (in-flight work must not be lost by housekeeping).
dsh::queue::prune() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_queue_help prune
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::queue::prune: expected <dir>'
    return $?
  fi
  local dir="$1" age_days=7 f
  shift
  while (( $# )); do
    case "$1" in
      --age-days)
        if (( $# < 2 )) || [[ ! "$2" =~ ^[0-9]+$ ]]; then
          dsh::core::fail "$DSH_RC_USAGE" \
            'dsh::queue: --age-days requires a non-negative integer'
          return $?
        fi
        age_days="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" "dsh::queue: unknown option: $1"
        return $?
        ;;
    esac
  done
  local state removed=0
  for state in done failed; do
    for f in "${dir}/${state}/"*.json; do
      [[ -f "$f" ]] || continue
      if [[ -z "$(find "$f" -mtime "+${age_days}" -print 2>/dev/null)" ]]; then
        continue
      fi
      rm -f -- "$f" || {
        dsh::core::fail "$DSH_RC_FAILURE" \
          'dsh::queue::prune: cannot remove: %1$s' "$f"
        return $?
      }
      removed=$((removed + 1))
    done
  done
  printf '%s\n' "$removed"
  return 0
}
