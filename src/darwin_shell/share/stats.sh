#!/usr/bin/env bash
# darwin-shell stats: generic counters, lists and messages with cross-process
# aggregation and atomic JSON export. This module does not interpret rc codes,
# read manifests, install traps or assemble notifications.

if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_stats_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_stats_self%/*}/i18n.sh" || return $?
    unset _dsh_private_stats_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_stats_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_stats_self%/*}/core.sh" || return $?
    unset _dsh_private_stats_self
  fi
fi
if ! declare -F dsh::file::atomic_write >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use file || return $?
  else
    _dsh_private_stats_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_stats_self%/*}/file.sh" || return $?
    unset _dsh_private_stats_self
  fi
fi

if [[ -n "${_dsh_private_stats_sourced:-}" ]]; then
  return 0
fi
_dsh_private_stats_sourced=1
readonly _dsh_private_stats_sourced

# Private containers exist so functions can share state; they are populated
# only by an explicit init call, never by sourcing this file.
declare -gA _dsh_private_stats_counters=()
declare -gA _dsh_private_stats_lists=()
declare -gA _dsh_private_stats_messages=()
declare -ga _dsh_private_stats_dims=()

_dsh_private_stats_help() {
  case "${1:-}" in
    init)
      dsh::i18n::t 'Usage: dsh::stats::init [--dims "a,b,c"]'
      printf '\n'
      dsh::i18n::t 'Reset private counters, lists and messages without touching the filesystem.'
      ;;
    record)
      dsh::i18n::t 'Usage: dsh::stats::record <dim> [n]'
      printf '\n'
      dsh::i18n::t 'Add n (default 1) to a named counter; no rc or business semantics.'
      ;;
    add)
      dsh::i18n::t 'Usage: dsh::stats::add <dim> <n>'
      printf '\n'
      dsh::i18n::t 'Add an integer to a named counter.'
      ;;
    list)
      dsh::i18n::t 'Usage: dsh::stats::list <name> <item>...'
      printf '\n'
      dsh::i18n::t 'Append string items to a named list.'
      ;;
    message)
      dsh::i18n::t 'Usage: dsh::stats::message <level> <text>'
      printf '\n'
      dsh::i18n::t 'Append a message under a named level.'
      ;;
    get)
      dsh::i18n::t 'Usage: dsh::stats::get <dim>'
      printf '\n'
      dsh::i18n::t 'Print the current value of a counter.'
      ;;
    result)
      dsh::i18n::t 'Usage: dsh::stats::result [--into VAR]'
      printf '\n'
      dsh::i18n::t 'Return a flat associative array of counter.*, list.* and msg.* keys.'
      ;;
    flush)
      dsh::i18n::t 'Usage: dsh::stats::flush <dir>'
      printf '\n'
      dsh::i18n::t 'Atomically write this process stats as <BASHPID>.stats using NUL records.'
      ;;
    merge)
      dsh::i18n::t 'Usage: dsh::stats::merge <dir>'
      printf '\n'
      dsh::i18n::t 'Merge every *.stats file into local state and remove merged files.'
      ;;
    dump_json)
      dsh::i18n::t 'Usage: dsh::stats::dump_json <file> [--started N] [--finished N] [--exit-code N] [--stage S]'
      printf '\n'
      dsh::i18n::t 'Atomically export counters, lists and messages as JSON via jq.'
      ;;
    *)
      dsh::i18n::t 'dsh::stats: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

_dsh_private_stats_safe_name() {
  [[ "${1:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
}

_dsh_private_stats_safe_var() {
  local name="${1:-}"
  _dsh_private_stats_safe_name "$name" || return 1
  case "$name" in
    BASH_ENV|ENV|IFS|PATH|PS4|SHELLOPTS|SECONDS|_dsh_private_stats_*) return 1 ;;
  esac
  return 0
}

# Public: reset all private state. No directory is created here.
dsh::stats::init() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help init
    return $?
  fi
  local dims='success,fail,skip,empty'
  while (( $# )); do
    case "$1" in
      --dims)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats: --dims requires a value'
          return $?
        fi
        dims="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  local -a parsed=()
  local IFS=','
  for dim in $dims; do
    if ! _dsh_private_stats_safe_name "$dim"; then
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::stats::init: invalid dimension name: %1$s' "$dim"
      return $?
    fi
    parsed+=("$dim")
  done
  if (( ${#parsed[@]} == 0 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::init: --dims must not be empty'
    return $?
  fi

  _dsh_private_stats_dims=("${parsed[@]}")
  _dsh_private_stats_counters=()
  _dsh_private_stats_lists=()
  _dsh_private_stats_messages=()
  local dim
  for dim in "${parsed[@]}"; do
    _dsh_private_stats_counters["$dim"]=0
  done
  return 0
}

# Public: add an integer to a counter.
dsh::stats::record() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help record
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::record: expected <dim>'
    return $?
  fi
  local dim="$1" n="${2:-1}"
  if ! _dsh_private_stats_safe_name "$dim"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::stats::record: invalid dimension name: %1$s' "$dim"
    return $?
  fi
  if [[ ! "$n" =~ ^-?[0-9]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::stats::record: value must be an integer: %1$s' "$n"
    return $?
  fi
  local current="${_dsh_private_stats_counters[$dim]:-0}"
  _dsh_private_stats_counters["$dim"]=$((current + n))
  return 0
}

dsh::stats::add() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help add
    return $?
  fi
  if (( $# != 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::add: expected <dim> <n>'
    return $?
  fi
  dsh::stats::record "$1" "$2"
  return $?
}

# Public: append items to a named list.
dsh::stats::list() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help list
    return $?
  fi
  if (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::list: expected <name> <item>...'
    return $?
  fi
  local name="$1"
  if ! _dsh_private_stats_safe_name "$name"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::stats::list: invalid list name: %1$s' "$name"
    return $?
  fi
  shift
  local key="${name}:${#_dsh_private_stats_lists[@]}" item
  for item in "$@"; do
    _dsh_private_stats_lists["$key"]="$item"
    key="${name}:${#_dsh_private_stats_lists[@]}"
  done
  return 0
}

# Public: append a message under a named level.
dsh::stats::message() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help message
    return $?
  fi
  if (( $# != 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::message: expected <level> <text>'
    return $?
  fi
  local level="$1"
  if ! _dsh_private_stats_safe_name "$level"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::stats::message: invalid level: %1$s' "$level"
    return $?
  fi
  _dsh_private_stats_messages["${level}:${#_dsh_private_stats_messages[@]}"]="$2"
  return 0
}

# Public: print a counter value.
dsh::stats::get() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help get
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::get: expected <dim>'
    return $?
  fi
  if ! _dsh_private_stats_safe_name "$1"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::stats::get: invalid dimension name: %1$s' "$1"
    return $?
  fi
  printf '%s\n' "${_dsh_private_stats_counters[$1]:-0}"
  return 0
}

# Public: hand the caller a flat associative array. Items with arbitrary text
# stay in values; keys encode structure without needing nested arrays.
dsh::stats::result() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help result
    return $?
  fi
  local into=''
  while (( $# )); do
    case "$1" in
      --into)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats: --into requires a value'
          return $?
        fi
        into="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if [[ -z "$into" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::result: --into is required'
    return $?
  fi
  if ! _dsh_private_stats_safe_var "$into"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::stats::result: --into requires a safe variable name: %1$s' "$into"
    return $?
  fi

  local -n _dsh_private_stats_ref="$into"
  _dsh_private_stats_ref=()
  local key name value
  for key in "${!_dsh_private_stats_counters[@]}"; do
    _dsh_private_stats_ref["counter.$key"]="${_dsh_private_stats_counters[$key]}"
  done
  for key in "${!_dsh_private_stats_lists[@]}"; do
    name="${key%%:*}"
    _dsh_private_stats_ref["list.$name.count"]=$(( \
      ${_dsh_private_stats_ref["list.$name.count"]:-0} + 1 ))
    _dsh_private_stats_ref["list.$name.${key#*:}"]="${_dsh_private_stats_lists[$key]}"
  done
  for key in "${!_dsh_private_stats_messages[@]}"; do
    name="${key%%:*}"
    _dsh_private_stats_ref["msg.$name.count"]=$(( \
      ${_dsh_private_stats_ref["msg.$name.count"]:-0} + 1 ))
    _dsh_private_stats_ref["msg.$name.${key#*:}"]="${_dsh_private_stats_messages[$key]}"
  done
  return 0
}

# Public: write this process's state as a NUL-delimited record file. NUL keeps
# newlines and backslashes in task descriptions intact.
dsh::stats::flush() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help flush
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::flush: expected <dir>'
    return $?
  fi
  local dir="$1"
  mkdir -p "$dir" || {
    dsh::core::fail "$DSH_RC_FAILURE" \
      'dsh::stats::flush: cannot create directory: %1$s' "$dir"
    return $?
  }
  local file="$dir/${BASHPID:-$$}.stats" key
  {
    for key in "${!_dsh_private_stats_counters[@]}"; do
      printf 'cnt\0%s\0%s\0' "$key" "${_dsh_private_stats_counters[$key]}"
    done
    for key in "${!_dsh_private_stats_lists[@]}"; do
      printf 'list\0%s\0%s\0' "${key%%:*}" "${_dsh_private_stats_lists[$key]}"
    done
    for key in "${!_dsh_private_stats_messages[@]}"; do
      printf 'msg\0%s\0%s\0' "${key%%:*}" "${_dsh_private_stats_messages[$key]}"
    done
  } | dsh::file::atomic_write "$file"
  return $?
}

# Public: merge every stats file in a directory, then remove only the files
# that were merged. No recursive directory removal.
dsh::stats::merge() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help merge
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::merge: expected <dir>'
    return $?
  fi
  local dir="$1" f kind name value
  [[ -d "$dir" ]] || return 0
  for f in "$dir"/*.stats; do
    [[ -f "$f" ]] || continue
    while IFS= read -r -d '' kind; do
      IFS= read -r -d '' name || return "$DSH_RC_FAILURE"
      IFS= read -r -d '' value || return "$DSH_RC_FAILURE"
      case "$kind" in
        cnt)
          if [[ ! "$value" =~ ^-?[0-9]+$ ]]; then
            dsh::core::fail "$DSH_RC_FAILURE" \
              'dsh::stats::merge: invalid counter in %1$s: %2$s' "$f" "$value"
            return $?
          fi
          _dsh_private_stats_counters["$name"]=$(( \
            ${_dsh_private_stats_counters[$name]:-0} + value ))
          ;;
        list) _dsh_private_stats_lists["${name}:${#_dsh_private_stats_lists[@]}"]="$value" ;;
        msg) _dsh_private_stats_messages["${name}:${#_dsh_private_stats_messages[@]}"]="$value" ;;
        *)
          dsh::core::fail "$DSH_RC_FAILURE" \
            'dsh::stats::merge: unknown record in %1$s: %2$s' "$f" "$kind"
          return $?
          ;;
      esac
    done < "$f"
    rm -f -- "$f" || {
      dsh::core::fail "$DSH_RC_FAILURE" \
        'dsh::stats::merge: cannot remove merged file: %1$s' "$f"
      return $?
    }
  done
  return 0
}

# Public: export state as JSON. jq is resolved at call time; a missing tool is
# a hard error so silent data loss cannot happen.
dsh::stats::dump_json() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_stats_help dump_json
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats::dump_json: expected <file>'
    return $?
  fi
  local target="$1" started=0 finished=0 exit_code=0 stage='' n
  shift
  while (( $# )); do
    case "$1" in
      --started|--finished|--exit-code|--stage)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats: %1$s requires a value' "$1"
          return $?
        fi
        case "$1" in
          --started) started="$2" ;;
          --finished) finished="$2" ;;
          --exit-code) exit_code="$2" ;;
          --stage) stage="$2" ;;
        esac
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::stats: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  for n in "$started" "$finished" "$exit_code"; do
    if [[ ! "$n" =~ ^-?[0-9]+$ ]]; then
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::stats::dump_json: numeric option requires an integer: %1$s' "$n"
      return $?
    fi
  done

  local bin
  if ! bin="$(dsh::core::tool jq 2>/dev/null)"; then
    dsh::core::fail "$DSH_RC_TRANSIENT" \
      'dsh::stats::dump_json: jq command unavailable'
    return $?
  fi

  local counters_json='{' key first=1
  for key in "${!_dsh_private_stats_counters[@]}"; do
    (( first )) || counters_json+=','
    first=0
    counters_json+="\"$key\":${_dsh_private_stats_counters[$key]}"
  done
  counters_json+='}'

  local -a keys=() group name
  for key in "${!_dsh_private_stats_lists[@]}"; do
    keys+=("$key")
  done
  local lists_json='{' lists_first=1 list_json
  local -A seen_lists=()
  for key in "${keys[@]}"; do
    name="${key%%:*}"
    [[ -n "${seen_lists[$name]+x}" ]] && continue
    seen_lists["$name"]=1
    local -a items=()
    for group in "${keys[@]}"; do
      [[ "${group%%:*}" == "$name" ]] && items+=("${_dsh_private_stats_lists[$group]}")
    done
    # jq builds the JSON array so arbitrary text is escaped correctly.
    if (( ${#items[@]} > 0 )); then
      list_json="$(printf '%s\0' "${items[@]}" | "$bin" -Rs \
        'split("\u0000") | map(select(length > 0))')" || return $?
    else
      list_json='[]'
    fi
    (( lists_first )) || lists_json+=','
    lists_first=0
    lists_json+="\"$name\":$list_json"
  done
  lists_json+='}'

  keys=()
  for key in "${!_dsh_private_stats_messages[@]}"; do
    keys+=("$key")
  done
  local messages_json='{' messages_first=1 message_json
  local -A seen_messages=()
  for key in "${keys[@]}"; do
    name="${key%%:*}"
    [[ -n "${seen_messages[$name]+x}" ]] && continue
    seen_messages["$name"]=1
    local -a items=()
    for group in "${keys[@]}"; do
      [[ "${group%%:*}" == "$name" ]] && items+=("${_dsh_private_stats_messages[$group]}")
    done
    if (( ${#items[@]} > 0 )); then
      message_json="$(printf '%s\0' "${items[@]}" | "$bin" -Rs \
        'split("\u0000") | map(select(length > 0))')" || return $?
    else
      message_json='[]'
    fi
    (( messages_first )) || messages_json+=','
    messages_first=0
    messages_json+="\"$name\":$message_json"
  done
  messages_json+='}'

  local json
  json="$("$bin" -n \
    --argjson started_at "$started" \
    --argjson finished_at "$finished" \
    --argjson exit_code "$exit_code" \
    --arg stage "$stage" \
    --argjson counters "$counters_json" \
    --argjson lists "$lists_json" \
    --argjson messages "$messages_json" \
    '{
      started_at: $started_at,
      finished_at: $finished_at,
      duration: ($finished_at - $started_at),
      exit_code: $exit_code,
      stage: $stage,
      counters: $counters,
      lists: $lists,
      messages: $messages
    }')" || {
    dsh::core::fail "$DSH_RC_FAILURE" \
      'dsh::stats::dump_json: jq failed to build JSON'
    return $?
  }
  printf '%s\n' "$json" | dsh::file::atomic_write "$target"
  return $?
}
