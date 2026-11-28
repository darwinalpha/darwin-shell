#!/usr/bin/env bash
# darwin-shell notify: data-driven message rendering and pluggable transports.
# This module owns neither delivery protocols nor business status semantics.

if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_notify_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_notify_self%/*}/i18n.sh" || return $?
    unset _dsh_private_notify_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_notify_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_notify_self%/*}/core.sh" || return $?
    unset _dsh_private_notify_self
  fi
fi

if [[ -n "${_dsh_private_notify_sourced:-}" ]]; then
  return 0
fi
_dsh_private_notify_sourced=1
readonly _dsh_private_notify_sourced

# Registration survives configure; rendering options and labels do not.
declare -gA _dsh_private_notify_cfg=()
declare -gA _dsh_private_notify_labels=()
declare -gA _dsh_private_notify_transports=()
declare -gA _dsh_private_notify_limits=()
declare -gA _dsh_private_notify_formatters=()

_dsh_private_notify_help() {
  case "${1:-}" in
    configure)
      dsh::i18n::t 'Usage: dsh::notify::configure [--max-chars N] [--head-lines N] [--tail-lines N] [--label KEY=TEXT]...'
      printf '\n'
      dsh::i18n::t 'Set rendering limits and custom labels; 0 means unlimited characters.'
      ;;
    transport)
      dsh::i18n::t 'Usage: dsh::notify::transport::register <name> <func> [--limit N]'
      printf '\n'
      dsh::i18n::t 'Register a transport that reads the message from stdin; N=0 means no cap.'
      ;;
    formatter)
      dsh::i18n::t 'Usage: dsh::notify::formatter::register <event> <func>'
      printf '\n'
      dsh::i18n::t 'Register func <event> <counters_name> <lists_name> <msgs_name> for an event.'
      ;;
    render)
      dsh::i18n::t 'Usage: dsh::notify::render <event> [key=value|list:key=value|msg:level=text]...'
      printf '\n'
      dsh::i18n::t 'Render a message to stdout without sending it.'
      ;;
    send)
      dsh::i18n::t 'Usage: dsh::notify::send <event> [--transport NAME] [protocol args...]'
      printf '\n'
      dsh::i18n::t 'Render, apply the transport cap and dispatch through a registered transport.'
      ;;
    from_result)
      dsh::i18n::t 'Usage: dsh::notify::from_result <array_name> [--event EVENT] [--transport NAME]'
      printf '\n'
      dsh::i18n::t 'Convert a flat stats::result array into the notify protocol and send it.'
      ;;
    *)
      dsh::i18n::t 'dsh::notify: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

_dsh_private_notify_name_ok() {
  [[ "${1:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
}

_dsh_private_notify_uint_ok() {
  [[ "${1:-}" =~ ^[0-9]+$ ]]
}

_dsh_private_notify_cfg_get() {
  case "$1" in
    max_chars) printf '%s' "${_dsh_private_notify_cfg[max_chars]:-0}" ;;
    head_lines) printf '%s' "${_dsh_private_notify_cfg[head_lines]:-10}" ;;
    tail_lines) printf '%s' "${_dsh_private_notify_cfg[tail_lines]:-10}" ;;
  esac
}

_dsh_private_notify_label() {
  local key="$1"
  if [[ -n "${_dsh_private_notify_labels[$key]:-}" ]]; then
    printf '%s' "${_dsh_private_notify_labels[$key]}"
  else
    printf '%s' "$key"
  fi
}

_dsh_private_notify_event_label() {
  case "$1" in
    done) dsh::i18n::t 'dsh::notify: completed' ;;
    interrupt) dsh::i18n::t 'dsh::notify: interrupted' ;;
    error) dsh::i18n::t 'dsh::notify: failed' ;;
    lock_failed) dsh::i18n::t 'dsh::notify: lock failed' ;;
    *) printf '%s' "$1" ;;
  esac
}

_dsh_private_notify_event_mark() {
  case "$1" in
    done) printf '[OK]' ;;
    interrupt) printf '[STOP]' ;;
    error) printf '[FAIL]' ;;
    lock_failed) printf '[LOCK]' ;;
    *) printf '[INFO]' ;;
  esac
}

# Split on newlines into an indexed array, preserving empty lines.
_dsh_private_notify_split() {
  local rest="$1" line
  local -n _dsh_private_notify_out="$2"
  _dsh_private_notify_out=()
  while [[ -n "$rest" ]]; do
    if [[ "$rest" == *$'\n'* ]]; then
      line="${rest%%$'\n'*}"
      rest="${rest#*$'\n'}"
    else
      line="$rest"
      rest=''
    fi
    _dsh_private_notify_out+=("$line")
  done
  (( ${#_dsh_private_notify_out[@]} )) || _dsh_private_notify_out+=('')
}

# Keep head and tail lines, then enforce a character cap if one still applies.
_dsh_private_notify_fit() {
  local text="$1" cap="$2" head="$3" tail="$4"
  if (( cap == 0 )) || (( ${#text} <= cap )); then
    printf '%s\n' "$text"
    return 0
  fi

  local -a lines=() kept=()
  _dsh_private_notify_split "$text" lines
  if (( ${#lines[@]} > head + tail )); then
    local i
    for ((i = 0; i < head; i++)); do
      kept+=("${lines[i]}")
    done
    kept+=("$(dsh::i18n::t 'dsh::notify: omitted %1$s lines' "$(( ${#lines[@]} - head - tail ))")")
    for ((i = ${#lines[@]} - tail; i < ${#lines[@]}; i++)); do
      kept+=("${lines[i]}")
    done
  else
    kept=("${lines[@]}")
  fi

  local out='' item
  for item in "${kept[@]}"; do
    if [[ -z "$out" ]]; then
      out="$item"
    else
      out+=$'\n'"$item"
    fi
  done
  if (( ${#out} > cap )); then
    local marker
    marker="$(dsh::i18n::t 'dsh::notify: truncated')"
    local room=$((cap - ${#marker}))
    if (( room < 2 )); then
      out="${out:0:cap}"
    else
      local head_chars=$((room * 2 / 3))
      local tail_chars=$((room - head_chars))
      if (( tail_chars > 0 )); then
        out="${out:0:head_chars}${marker}${out: -tail_chars}"
      else
        out="${out:0:head_chars}${marker}"
      fi
    fi
  fi
  printf '%s\n' "$out"
}

_dsh_private_notify_parse() {
  local -n _dsh_private_notify_c_ref="$1"
  local -n _dsh_private_notify_l_ref="$2"
  local -n _dsh_private_notify_m_ref="$3"
  shift 3

  local kv key value
  for kv in "$@"; do
    case "$kv" in
      list:*)
        key="${kv#list:}"
        key="${key%%=*}"
        value="${kv#list:*=}"
        [[ -n "$key" && "$value" != "$kv" ]] || continue
        _dsh_private_notify_l_ref["$key"]+="$value"$'\n'
        ;;
      msg:*)
        key="${kv#msg:}"
        key="${key%%=*}"
        value="${kv#msg:*=}"
        [[ -n "$key" && "$value" != "$kv" ]] || continue
        _dsh_private_notify_m_ref["$key"]+="$value"$'\n'
        ;;
      *=*)
        key="${kv%%=*}"
        value="${kv#*=}"
        [[ -n "$key" ]] && _dsh_private_notify_c_ref["$key"]="$value"
        ;;
    esac
  done
}

# Public: set rendering options. Repeated calls replace options and labels.
dsh::notify::configure() {
  if [[ "${1:-}" == --help ]]; then
    _dsh_private_notify_help configure
    return $?
  fi

  local -A labels=()
  local max_chars=0 head_lines=10 tail_lines=10 key value
  while (( $# )); do
    case "$1" in
      --max-chars|--head-lines|--tail-lines)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: option requires a value: %1$s' "$1"
          return $?
        fi
        _dsh_private_notify_uint_ok "$2" || {
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: expected a non-negative integer: %1$s' "$2"
          return $?
        }
        case "$1" in
          --max-chars) max_chars="$2" ;;
          --head-lines) head_lines="$2" ;;
          --tail-lines) tail_lines="$2" ;;
        esac
        shift 2
        ;;
      --label)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: option requires a value: %1$s' "$1"
          return $?
        fi
        key="${2%%=*}"
        value="${2#*=}"
        if [[ "$value" == "$2" ]] || ! _dsh_private_notify_name_ok "$key"; then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: invalid label: %1$s' "$2"
          return $?
        fi
        labels["$key"]="$value"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: invalid option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  _dsh_private_notify_cfg=([max_chars]="$max_chars" [head_lines]="$head_lines" [tail_lines]="$tail_lines")
  _dsh_private_notify_labels=()
  for key in "${!labels[@]}"; do
    _dsh_private_notify_labels["$key"]="${labels[$key]}"
  done
}

# Public: register a delivery function. It receives <event> <name> and reads
# the complete message from stdin, so long text never goes through argv.
dsh::notify::transport::register() {
  if [[ "${1:-}" == --help ]]; then
    _dsh_private_notify_help transport
    return $?
  fi
  if (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: expected <name> <func>'
    return $?
  fi
  local name="$1" func="$2" limit=0
  shift 2
  while (( $# )); do
    case "$1" in
      --limit)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: option requires a value: %1$s' "$1"
          return $?
        fi
        _dsh_private_notify_uint_ok "$2" || {
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: expected a non-negative integer: %1$s' "$2"
          return $?
        }
        limit="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: invalid option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if ! _dsh_private_notify_name_ok "$name"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: invalid name: %1$s' "$name"
    return $?
  fi
  if ! declare -F "$func" >/dev/null 2>&1; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: transport requires a function: %1$s' "$func"
    return $?
  fi
  _dsh_private_notify_transports["$name"]="$func"
  _dsh_private_notify_limits["$name"]="$limit"
}

# Public: override rendering for an event. The function receives the event and
# the names of three associative arrays it may read via nameref.
dsh::notify::formatter::register() {
  if [[ "${1:-}" == --help ]]; then
    _dsh_private_notify_help formatter
    return $?
  fi
  if (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: expected <event> <func>'
    return $?
  fi
  local event="$1" func="$2"
  if [[ -z "$event" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: invalid name: %1$s' "$event"
    return $?
  fi
  if ! declare -F "$func" >/dev/null 2>&1; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: transport requires a function: %1$s' "$func"
    return $?
  fi
  _dsh_private_notify_formatters["$event"]="$func"
}

_dsh_private_notify_default_render() {
  local event="$1"
  local -n _dsh_private_notify_c="$2"
  local -n _dsh_private_notify_l="$3"
  local -n _dsh_private_notify_m="$4"

  local headline='' status='' duration='' exit_code='' report='' script=''
  headline="${_dsh_private_notify_c[headline]:-}"
  status="${_dsh_private_notify_c[status]:-}"
  duration="${_dsh_private_notify_c[duration]:-}"
  exit_code="${_dsh_private_notify_c[exit_code]:-}"
  report="${_dsh_private_notify_c[report]:-}"
  script="${_dsh_private_notify_c[script]:-}"

  local -a counter_keys=() parts=() items=()
  local key
  for key in "${!_dsh_private_notify_c[@]}"; do
    case "$key" in
      headline|status|duration|exit_code|report|script|started_at|finished_at) continue ;;
    esac
    counter_keys+=("$key")
  done

  local first
  first="$(_dsh_private_notify_event_mark "$event") $(_dsh_private_notify_event_label "$event")"
  [[ -z "$script" ]] || first+=" ${script}"

  if [[ -n "$headline" ]]; then
    parts+=("$headline")
  else
    for key in "${counter_keys[@]}"; do
      parts+=("$(_dsh_private_notify_label "$key")=${_dsh_private_notify_c[$key]}")
    done
  fi
  for key in "${parts[@]}"; do
    first+=" · $key"
  done
  printf '%s\n' "$first"

  [[ -z "$status" ]] || dsh::i18n::t 'dsh::notify: Status: %1$s' "$status"
  [[ -z "$duration" ]] || dsh::i18n::t 'dsh::notify: Duration: %1$s' "$duration"
  [[ -z "$exit_code" ]] || dsh::i18n::t 'dsh::notify: Exit code: %1$s' "$exit_code"

  if [[ -n "$headline" ]] && (( ${#counter_keys[@]} > 0 )); then
    printf '\n%s\n' "$(dsh::i18n::t 'dsh::notify: Counters:')"
    for key in "${counter_keys[@]}"; do
      printf '  %s: %s\n' "$(_dsh_private_notify_label "$key")" "${_dsh_private_notify_c[$key]}"
    done
  fi

  for key in "${!_dsh_private_notify_l[@]}"; do
    printf '\n%s\n' "$(_dsh_private_notify_label "$key")"
    _dsh_private_notify_split "${_dsh_private_notify_l[$key]}" items
    local line
    for line in "${items[@]}"; do
      printf '  - %s\n' "$line"
    done
  done

  for key in "${!_dsh_private_notify_m[@]}"; do
    printf '\n%s\n' "$(_dsh_private_notify_label "$key")"
    _dsh_private_notify_split "${_dsh_private_notify_m[$key]}" items
    local message
    for message in "${items[@]}"; do
      printf '  - %s\n' "$message"
    done
  done

  [[ -z "$report" ]] || printf '\n%s\n' "$(dsh::i18n::t 'dsh::notify: Report: %1$s' "$report")"
}

# Public: render a message without sending it.
dsh::notify::render() {
  if [[ "${1:-}" == --help ]]; then
    _dsh_private_notify_help render
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: expected <event>'
    return $?
  fi
  local event="$1"
  shift

  local -A counters=() lists=() messages=()
  _dsh_private_notify_parse counters lists messages "$@" || return $?

  local formatter="${_dsh_private_notify_formatters[$event]:-}"
  if [[ -n "$formatter" ]]; then
    "$formatter" "$event" counters lists messages
    return $?
  fi
  _dsh_private_notify_default_render "$event" counters lists messages
}

# Public: render, cap and dispatch through a registered transport.
dsh::notify::send() {
  if [[ "${1:-}" == --help ]]; then
    _dsh_private_notify_help send
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: expected <event>'
    return $?
  fi
  local event="$1" transport=''
  shift

  while [[ "${1:-}" == --transport ]]; do
    if (( $# < 2 )); then
      dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: option requires a value: %1$s' "$1"
      return $?
    fi
    transport="$2"
    shift 2
  done

  if [[ -z "$transport" ]]; then
    if (( ${#_dsh_private_notify_transports[@]} == 1 )); then
      transport="${!_dsh_private_notify_transports[@]}"
    elif (( ${#_dsh_private_notify_transports[@]} == 0 )); then
      dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: no transport registered'
      return $?
    else
      dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: transport required; use --transport NAME'
      return $?
    fi
  fi

  local func="${_dsh_private_notify_transports[$transport]:-}"
  if [[ -z "$func" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: unknown transport: %1$s' "$transport"
    return $?
  fi

  local message cap transport_cap
  message="$(dsh::notify::render "$event" "$@")" || return $?
  cap="$(_dsh_private_notify_cfg_get max_chars)"
  transport_cap="${_dsh_private_notify_limits[$transport]:-0}"
  if (( transport_cap > 0 )) && { (( cap == 0 )) || (( transport_cap < cap )); }; then
    cap="$transport_cap"
  fi
  message="$(_dsh_private_notify_fit "$message" "$cap" \
    "$(_dsh_private_notify_cfg_get head_lines)" \
    "$(_dsh_private_notify_cfg_get tail_lines)")"

  "$func" "$event" "$transport" <<< "$message"
}

# Public: convert a flat stats::result array into the protocol and send it.
dsh::notify::from_result() {
  if [[ "${1:-}" == --help ]]; then
    _dsh_private_notify_help from_result
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: expected <array_name>'
    return $?
  fi

  local _dsh_private_notify_source_name="$1"
  shift
  if [[ "$_dsh_private_notify_source_name" == _dsh_private_notify_* ]] || ! _dsh_private_notify_name_ok "$_dsh_private_notify_source_name"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: unsafe variable name: %1$s' "$_dsh_private_notify_source_name"
    return $?
  fi
  if ! declare -p "$_dsh_private_notify_source_name" >/dev/null 2>&1; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: unsafe variable name: %1$s' "$_dsh_private_notify_source_name"
    return $?
  fi

  local -n _dsh_private_notify_source="$_dsh_private_notify_source_name"
  local _dsh_private_notify_event='done' _dsh_private_notify_transport=''
  while (( $# )); do
    case "$1" in
      --event|--transport)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: option requires a value: %1$s' "$1"
          return $?
        fi
        if [[ "$1" == --event ]]; then
          _dsh_private_notify_event="$2"
        else
          _dsh_private_notify_transport="$2"
        fi
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::notify: invalid option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  local -a _dsh_private_notify_payload=() _dsh_private_notify_list_items=() _dsh_private_notify_message_items=()
  local _dsh_private_notify_key _dsh_private_notify_value _dsh_private_notify_rest
  local _dsh_private_notify_name _dsh_private_notify_index
  for _dsh_private_notify_key in "${!_dsh_private_notify_source[@]}"; do
    _dsh_private_notify_value="${_dsh_private_notify_source[$_dsh_private_notify_key]}"
    case "$_dsh_private_notify_key" in
      counter.*)
        _dsh_private_notify_payload+=("${_dsh_private_notify_key#counter.}=$_dsh_private_notify_value")
        ;;
      list.*.*)
        _dsh_private_notify_rest="${_dsh_private_notify_key#list.}"
        _dsh_private_notify_name="${_dsh_private_notify_rest%.*}"
        _dsh_private_notify_index="${_dsh_private_notify_rest##*.}"
        [[ "$_dsh_private_notify_index" =~ ^[0-9]+$ ]] || continue
        _dsh_private_notify_list_items[_dsh_private_notify_index]="list:${_dsh_private_notify_name}=$_dsh_private_notify_value"
        ;;
      msg.*.*)
        _dsh_private_notify_rest="${_dsh_private_notify_key#msg.}"
        _dsh_private_notify_name="${_dsh_private_notify_rest%.*}"
        _dsh_private_notify_index="${_dsh_private_notify_rest##*.}"
        [[ "$_dsh_private_notify_index" =~ ^[0-9]+$ ]] || continue
        _dsh_private_notify_message_items[_dsh_private_notify_index]="msg:${_dsh_private_notify_name}=$_dsh_private_notify_value"
        ;;
    esac
  done
  for _dsh_private_notify_value in "${_dsh_private_notify_list_items[@]}"; do
    _dsh_private_notify_payload+=("$_dsh_private_notify_value")
  done
  for _dsh_private_notify_value in "${_dsh_private_notify_message_items[@]}"; do
    _dsh_private_notify_payload+=("$_dsh_private_notify_value")
  done

  if [[ -n "$_dsh_private_notify_transport" ]]; then
    dsh::notify::send "$_dsh_private_notify_event" --transport "$_dsh_private_notify_transport" \
      "${_dsh_private_notify_payload[@]}"
  else
    dsh::notify::send "$_dsh_private_notify_event" "${_dsh_private_notify_payload[@]}"
  fi
}
