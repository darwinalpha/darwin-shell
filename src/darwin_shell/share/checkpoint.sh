#!/usr/bin/env bash
# darwin-shell checkpoint: generic, content-agnostic task markers.
# Four mutually exclusive states are distinguished by file prefixes. This
# module never interprets marker JSON, never installs a trap, never changes
# shell options and never exits on behalf of the caller.

if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_checkpoint_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_checkpoint_self%/*}/i18n.sh" || return $?
    unset _dsh_private_checkpoint_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_checkpoint_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_checkpoint_self%/*}/core.sh" || return $?
    unset _dsh_private_checkpoint_self
  fi
fi
if ! declare -F dsh::file::atomic_write >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use file || return $?
  else
    _dsh_private_checkpoint_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_checkpoint_self%/*}/file.sh" || return $?
    unset _dsh_private_checkpoint_self
  fi
fi

if [[ -n "${_dsh_private_checkpoint_sourced:-}" ]]; then
  return 0
fi
_dsh_private_checkpoint_sourced=1
readonly _dsh_private_checkpoint_sourced

# Configuration lives only in module-private state and is populated by an
# explicit configure call; sourcing this file has no filesystem side effects.
declare -gA _dsh_private_checkpoint_cfg=(
  [root]=''
  [layout]='<stage>/<source>/<type>/<date>/<file>.json'
  [done_prefix]=''
  [empty_prefix]='empty.'
  [fail_prefix]='fail.'
  [skip_prefix]='skip.'
)
declare -ga _dsh_private_checkpoint_slots=()

_dsh_private_checkpoint_help() {
  case "${1:-}" in
    configure)
      dsh::i18n::t 'Usage: dsh::checkpoint::configure --root DIR --layout TEMPLATE [--done-prefix P] [--empty-prefix P] [--fail-prefix P] [--skip-prefix P]'
      printf '\n'
      dsh::i18n::t 'Set the checkpoint root, path layout and state file prefixes.'
      ;;
    path)
      dsh::i18n::t 'Usage: dsh::checkpoint::path key=value [key=value...]'
      printf '\n'
      dsh::i18n::t 'Expand the configured layout into a base marker path.'
      ;;
    state)
      dsh::i18n::t 'Usage: dsh::checkpoint::state <path>'
      printf '\n'
      dsh::i18n::t 'Print done, empty, fail, skip or none for a base marker path.'
      ;;
    mark)
      dsh::i18n::t 'Usage: dsh::checkpoint::mark <path> <done|empty|fail|skip> [--json JSON]'
      printf '\n'
      dsh::i18n::t 'Atomically publish one state marker and clear the other three.'
      ;;
    read)
      dsh::i18n::t 'Usage: dsh::checkpoint::read <path> [--state STATE]'
      printf '\n'
      dsh::i18n::t 'Print marker JSON verbatim; no schema or field interpretation.'
      ;;
    clear)
      dsh::i18n::t 'Usage: dsh::checkpoint::clear <path> [--state STATE]'
      printf '\n'
      dsh::i18n::t 'Remove markers for a base path, or only one state.'
      ;;
    *)
      dsh::i18n::t 'dsh::checkpoint: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

_dsh_private_checkpoint_safe_file() {
  local name="${1:-}"
  [[ "$name" != */* ]] || return 1
  [[ "$name" != '..' && "$name" != '.' ]] || return 1
  [[ "$name" != *'..'* ]] || return 1
  return 0
}

_dsh_private_checkpoint_valid_state() {
  case "${1:-}" in
    done|empty|fail|skip) return 0 ;;
    *) return 1 ;;
  esac
}

# State files are checked most-severe first. A well-formed mark leaves exactly
# one file; this order only defines behaviour for a partially cleared marker.
_dsh_private_checkpoint_file_for() {
  local base="$1" state="$2" dir name
  dir="${base%/*}"
  name="${base##*/}"
  if [[ "$dir" == "$base" ]]; then
    dir='.'
  fi
  case "$state" in
    done) printf '%s/%s\n' "$dir" "$name" ;;
    empty) printf '%s/%s%s\n' "$dir" "${_dsh_private_checkpoint_cfg[empty_prefix]}" "$name" ;;
    fail) printf '%s/%s%s\n' "$dir" "${_dsh_private_checkpoint_cfg[fail_prefix]}" "$name" ;;
    skip) printf '%s/%s%s\n' "$dir" "${_dsh_private_checkpoint_cfg[skip_prefix]}" "$name" ;;
    *) return 1 ;;
  esac
}

# Public: set the root, layout and prefixes. Values are private; no directory
# is created here so sourcing and configuring stay side-effect free.
dsh::checkpoint::configure() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_checkpoint_help configure
    return $?
  fi
  local root='' layout=''
  local done_p="${_dsh_private_checkpoint_cfg[done_prefix]}"
  local empty_p="${_dsh_private_checkpoint_cfg[empty_prefix]}"
  local fail_p="${_dsh_private_checkpoint_cfg[fail_prefix]}"
  local skip_p="${_dsh_private_checkpoint_cfg[skip_prefix]}"
  while (( $# )); do
    case "$1" in
      --root|--layout|--done-prefix|--empty-prefix|--fail-prefix|--skip-prefix)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: %1$s requires a value' "$1"
          return $?
        fi
        case "$1" in
          --root) root="$2" ;;
          --layout) layout="$2" ;;
          --done-prefix) done_p="$2" ;;
          --empty-prefix) empty_p="$2" ;;
          --fail-prefix) fail_p="$2" ;;
          --skip-prefix) skip_p="$2" ;;
        esac
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if [[ -z "$root" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint::configure: --root requires a directory'
    return $?
  fi
  if [[ -z "$layout" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint::configure: --layout requires a template'
    return $?
  fi
  local prefix
  for prefix in "$done_p" "$empty_p" "$fail_p" "$skip_p"; do
    if ! _dsh_private_checkpoint_safe_file "$prefix"; then
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::checkpoint::configure: prefix must not contain a path separator: %1$s' "$prefix"
      return $?
    fi
  done

  local -a slots=()
  local rest="$layout" slot
  while [[ "$rest" == *'<'*'>'* ]]; do
    rest="${rest#*'<'}"
    slot="${rest%%'>'*}"
    [[ -n "$slot" ]] || {
      dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint::configure: empty layout placeholder'
      return $?
    }
    _dsh_private_checkpoint_safe_file "$slot" || {
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::checkpoint::configure: invalid layout placeholder: %1$s' "$slot"
      return $?
    }
    slots+=("$slot")
    rest="${rest#*'>'}"
  done
  if (( ${#slots[@]} == 0 )); then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::checkpoint::configure: --layout needs at least one <placeholder>'
    return $?
  fi

  _dsh_private_checkpoint_cfg[root]="$root"
  _dsh_private_checkpoint_cfg[layout]="$layout"
  _dsh_private_checkpoint_cfg[done_prefix]="$done_p"
  _dsh_private_checkpoint_cfg[empty_prefix]="$empty_p"
  _dsh_private_checkpoint_cfg[fail_prefix]="$fail_p"
  _dsh_private_checkpoint_cfg[skip_prefix]="$skip_p"
  _dsh_private_checkpoint_slots=("${slots[@]}")
  return 0
}

# Public: expand the layout with key=value pairs. Empty values collapse the
# corresponding path segment, so a missing key can omit a directory layer.
dsh::checkpoint::path() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_checkpoint_help path
    return $?
  fi
  if [[ -z "${_dsh_private_checkpoint_cfg[root]}" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: configure must be called first'
    return $?
  fi
  local -A values=()
  local item key value
  for item in "$@"; do
    [[ "$item" == *=* ]] || {
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::checkpoint::path: expected key=value: %1$s' "$item"
      return $?
    }
    key="${item%%=*}"
    value="${item#*=}"
    _dsh_private_checkpoint_safe_file "$key" || {
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::checkpoint::path: invalid key: %1$s' "$key"
      return $?
    }
    values["$key"]="$value"
  done

  local slot
  for slot in "${_dsh_private_checkpoint_slots[@]}"; do
    if [[ -z "${values[$slot]+x}" ]]; then
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::checkpoint::path: missing value for %1$s' "$slot"
      return $?
    fi
  done

  local expanded="${_dsh_private_checkpoint_cfg[layout]}" result=''
  while [[ "$expanded" == *'<'*'>'* ]]; do
    result+="${expanded%%'<'*}"
    slot="${expanded#*'<'}"
    slot="${slot%%'>'*}"
    result+="${values[$slot]}"
    expanded="${expanded#*'>'}"
  done
  result+="$expanded"
  # Collapse repeated separators so an empty value removes one directory layer.
  while [[ "$result" == *'//'* ]]; do
    result="${result//\/\//\/}"
  done
  printf '%s/%s\n' "${_dsh_private_checkpoint_cfg[root]}" "$result"
  return 0
}

# Public: detect which state marker exists for a base path.
dsh::checkpoint::state() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_checkpoint_help state
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint::state: expected <path>'
    return $?
  fi
  local base="$1" state file
  for state in fail skip empty done; do
    file="$(_dsh_private_checkpoint_file_for "$base" "$state")" || return $?
    if [[ -f "$file" ]]; then
      printf '%s\n' "$state"
      return 0
    fi
  done
  printf 'none\n'
  return 0
}

# Public: publish a marker. The target is written atomically first; the other
# state files are removed afterwards. No JSON field is interpreted.
dsh::checkpoint::mark() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_checkpoint_help mark
    return $?
  fi
  if (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint::mark: expected <path> <state>'
    return $?
  fi
  local base="$1" state="$2" json='{}'
  shift 2
  while (( $# )); do
    case "$1" in
      --json)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: --json requires a value'
          return $?
        fi
        json="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if ! _dsh_private_checkpoint_valid_state "$state"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::checkpoint::mark: invalid state: %1$s' "$state"
    return $?
  fi

  local target dir other file
  target="$(_dsh_private_checkpoint_file_for "$base" "$state")" || return $?
  dir="${target%/*}"
  mkdir -p "$dir" || {
    dsh::core::fail "$DSH_RC_FAILURE" \
      'dsh::checkpoint::mark: cannot create directory: %1$s' "$dir"
    return $?
  }
  printf '%s\n' "$json" | dsh::file::atomic_write "$target" || return $?
  for other in done empty fail skip; do
    [[ "$other" == "$state" ]] && continue
    file="$(_dsh_private_checkpoint_file_for "$base" "$other")" || return $?
    rm -f -- "$file" || {
      dsh::core::fail "$DSH_RC_FAILURE" \
        'dsh::checkpoint::mark: cannot clear marker: %1$s' "$file"
      return $?
    }
  done
  return 0
}

# Public: print marker JSON verbatim. No jq, no schema, no field lookup.
dsh::checkpoint::read() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_checkpoint_help read
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint::read: expected <path>'
    return $?
  fi
  local base="$1" state='' file
  shift
  while (( $# )); do
    case "$1" in
      --state)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: --state requires a value'
          return $?
        fi
        state="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if [[ -z "$state" ]]; then
    state="$(dsh::checkpoint::state "$base")" || return $?
    [[ "$state" != none ]] || {
      dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint::read: no marker for %1$s' "$base"
      return $?
    }
  fi
  if ! _dsh_private_checkpoint_valid_state "$state"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::checkpoint::read: invalid state: %1$s' "$state"
    return $?
  fi
  file="$(_dsh_private_checkpoint_file_for "$base" "$state")" || return $?
  if [[ ! -f "$file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::checkpoint::read: marker not found: %1$s' "$file"
    return $?
  fi
  cat -- "$file"
  return $?
}

# Public: remove one or all state markers for a base path.
dsh::checkpoint::clear() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_checkpoint_help clear
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint::clear: expected <path>'
    return $?
  fi
  local base="$1" state='' file
  shift
  while (( $# )); do
    case "$1" in
      --state)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: --state requires a value'
          return $?
        fi
        state="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::checkpoint: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if [[ -n "$state" ]] && ! _dsh_private_checkpoint_valid_state "$state"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::checkpoint::clear: invalid state: %1$s' "$state"
    return $?
  fi
  local current
  for current in done empty fail skip; do
    [[ -z "$state" || "$current" == "$state" ]] || continue
    file="$(_dsh_private_checkpoint_file_for "$base" "$current")" || return $?
    rm -f -- "$file" || {
      dsh::core::fail "$DSH_RC_FAILURE" \
        'dsh::checkpoint::clear: cannot remove marker: %1$s' "$file"
      return $?
    }
  done
  return 0
}
