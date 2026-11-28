#!/usr/bin/env bash
# darwin-shell cli: declarative, spec-driven argument parsing.
# A spec is declared once with flag/value/optional_value/mutex calls; run then
# parses arguments, validates them and writes results into caller-owned
# variables. Unrecognised arguments are preserved for downstream passthrough.
# No business flags, date rules or calendar logic live in this module.

# Dependencies sit below this module. Load them before the guard so a failed
# dependency is retryable on the next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_cli_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_cli_self%/*}/i18n.sh" || return $?
    unset _dsh_private_cli_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_cli_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_cli_self%/*}/core.sh" || return $?
    unset _dsh_private_cli_self
  fi
fi

if [[ -n "${_dsh_private_cli_sourced:-}" ]]; then
  return 0
fi
_dsh_private_cli_sourced=1
readonly _dsh_private_cli_sourced

# Spec metadata. Keys are "<spec>:<option>" for per-option data and the bare
# spec name for ordered option lists and mutex groups.
declare -gA _dsh_private_cli_order=()
declare -gA _dsh_private_cli_kind=()
declare -gA _dsh_private_cli_byname=()
declare -gA _dsh_private_cli_shortname=()
declare -gA _dsh_private_cli_into=()
declare -gA _dsh_private_cli_check=()
declare -gA _dsh_private_cli_helptxt=()
declare -gA _dsh_private_cli_required=()
declare -gA _dsh_private_cli_default=()
declare -gA _dsh_private_cli_mutex=()
declare -gA _dsh_private_cli_seen=()

# The only output array for unrecognised / passthrough arguments. Callers take
# it via dsh::cli::remaining_append and clear it with spec creation or a new
# run. A single owned array avoids the shared-global juggling in the old code.
declare -ga DSH_CLI_REMAINING=()

# Variables that must never be written by a parsed option: they can change
# shell or process behaviour before the caller regains control.
readonly _dsh_private_cli_forbidden_vars=' BASH_ENV ENV SHELLOPTS BASHOPTS IFS CDPATH PROMPT_COMMAND LD_PRELOAD '

_dsh_private_cli_help() {
  case "${1:-}" in
    spec)
      dsh::i18n::t 'Usage: dsh::cli::spec <name> [--help]'
      printf '\n'
      dsh::i18n::t 'Create or reset a named option spec. No filesystem access.'
      ;;
    flag)
      dsh::i18n::t 'Usage: dsh::cli::flag <spec> <name> [--short S] [--into VAR] [--help MSGID]'
      printf '\n'
      dsh::i18n::t 'Declare a boolean option; parsing writes true into VAR.'
      ;;
    value)
      dsh::i18n::t 'Usage: dsh::cli::value <spec> <name> [--short S] [--into VAR] [--required] [--check FN] [--default D] [--help MSGID]'
      printf '\n'
      dsh::i18n::t 'Declare an option that requires a value. FN is a caller-supplied validator.'
      ;;
    optional_value)
      dsh::i18n::t 'Usage: dsh::cli::optional_value <spec> <name> [--into VAR] [--default D] [--help MSGID]'
      printf '\n'
      dsh::i18n::t 'Declare an option whose value is optional; use --default when absent.'
      ;;
    mutex)
      dsh::i18n::t 'Usage: dsh::cli::mutex <spec> <name1> <name2> [...]'
      printf '\n'
      dsh::i18n::t 'Declare a mutually exclusive group. Repeated calls add groups.'
      ;;
    help)
      dsh::i18n::t 'Usage: dsh::cli::help <spec>'
      printf '\n'
      dsh::i18n::t 'Print the generated help table for a spec to stdout.'
      ;;
    run)
      dsh::i18n::t 'Usage: dsh::cli::run <spec> [--] <args...>'
      printf '\n'
      dsh::i18n::t 'Parse arguments by spec. Returns 2 on help or usage errors; never exits.'
      ;;
    remaining_append)
      dsh::i18n::t 'Usage: dsh::cli::remaining_append <array-name>'
      printf '\n'
      dsh::i18n::t 'Append DSH_CLI_REMAINING to a caller-owned array via nameref.'
      ;;
    *)
      dsh::i18n::t 'dsh::cli: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

_dsh_private_cli_fail() {
  dsh::core::fail "$DSH_RC_USAGE" "$@"
  return $?
}

_dsh_private_cli_valid_spec() {
  [[ "${1:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
}

_dsh_private_cli_valid_option() {
  [[ "${1:-}" =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]]
}

_dsh_private_cli_valid_var() {
  local var="${1:-}"
  [[ "$var" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  [[ "$_dsh_private_cli_forbidden_vars" != *" $var "* ]]
}

_dsh_private_cli_ensure_spec() {
  if ! _dsh_private_cli_valid_spec "$1"; then
    _dsh_private_cli_fail 'dsh::cli: invalid spec name: %1$s' "${1:-<empty>}"
    return $?
  fi
  if [[ -z "${_dsh_private_cli_order[$1]+x}" ]]; then
    return 0
  fi
  return 0
}

_dsh_private_cli_register() {
  local kind="$1" spec="$2" name="$3"
  local short='' into='' check='' default='' help='' required=0
  shift 3
  while (( $# )); do
    case "$1" in
      --short)
        if (( $# < 2 )); then
          _dsh_private_cli_fail 'dsh::cli: --short requires a value'
          return $?
        fi
        short="$2"
        shift 2
        ;;
      --into)
        if (( $# < 2 )); then
          _dsh_private_cli_fail 'dsh::cli: --into requires a value'
          return $?
        fi
        into="$2"
        shift 2
        ;;
      --check)
        if (( $# < 2 )); then
          _dsh_private_cli_fail 'dsh::cli: --check requires a value'
          return $?
        fi
        check="$2"
        shift 2
        ;;
      --default)
        if (( $# < 2 )); then
          _dsh_private_cli_fail 'dsh::cli: --default requires a value'
          return $?
        fi
        default="$2"
        shift 2
        ;;
      --help)
        if (( $# < 2 )); then
          _dsh_private_cli_fail 'dsh::cli: --help requires a value'
          return $?
        fi
        help="$2"
        shift 2
        ;;
      --required)
        required=1
        shift
        ;;
      *)
        _dsh_private_cli_fail 'dsh::cli: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  _dsh_private_cli_ensure_spec "$spec" || return $?
  if ! _dsh_private_cli_valid_option "$name"; then
    _dsh_private_cli_fail 'dsh::cli: invalid option name: %1$s' "${name:-<empty>}"
    return $?
  fi
  if [[ -n "$into" ]] && ! _dsh_private_cli_valid_var "$into"; then
    _dsh_private_cli_fail 'dsh::cli: invalid target variable: %1$s' "$into"
    return $?
  fi
  if [[ "$short" == -* ]] || [[ "$short" == *,* ]]; then
    _dsh_private_cli_fail 'dsh::cli: invalid short name: %1$s' "$short"
    return $?
  fi
  if [[ -n "$check" ]] && [[ "$kind" != value ]]; then
    _dsh_private_cli_fail 'dsh::cli: --check is only valid for value options'
    return $?
  fi

  local key="$spec:$name"
  if [[ -n "${_dsh_private_cli_kind[$key]+x}" ]]; then
    _dsh_private_cli_fail 'dsh::cli: option already declared: %1$s' "$name"
    return $?
  fi
  if [[ -n "$short" ]]; then
    local short_key="$spec:$short"
    if [[ -n "${_dsh_private_cli_byname[$short_key]+x}" ]]; then
      _dsh_private_cli_fail 'dsh::cli: short name already declared: %1$s' "$short"
      return $?
    fi
    _dsh_private_cli_byname[$short_key]="$name"
  fi

  _dsh_private_cli_byname[$key]="$name"
  _dsh_private_cli_shortname[$key]="$short"
  _dsh_private_cli_kind[$key]="$kind"
  _dsh_private_cli_into[$key]="$into"
  _dsh_private_cli_check[$key]="$check"
  _dsh_private_cli_default[$key]="$default"
  _dsh_private_cli_helptxt[$key]="$help"
  _dsh_private_cli_required[$key]="$required"
  if [[ -z "${_dsh_private_cli_order[$spec]:-}" ]]; then
    _dsh_private_cli_order[$spec]="$name"
  else
    _dsh_private_cli_order[$spec]+=" $name"
  fi
  return 0
}

_dsh_private_cli_write() {
  local into="$1" value="$2"
  [[ -n "$into" ]] || return 0
  printf -v "$into" '%s' "$value"
}

_dsh_private_cli_reset_spec() {
  local spec="$1" array key
  # Reset must remove per-option metadata as well as the order list; otherwise
  # re-declaring a spec would keep stale options from the previous definition.
  for array in order kind byname shortname into check helptxt required default mutex seen; do
    local -n target="_dsh_private_cli_${array}"
    for key in "${!target[@]}"; do
      if [[ "$key" == "$spec" ]] || [[ "$key" == "$spec:"* ]]; then
        unset "target[$key]"
      fi
    done
  done
}

# Public: create or reset a named spec.
dsh::cli::spec() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_cli_help spec
    return $?
  fi
  if (( $# != 1 )); then
    _dsh_private_cli_fail 'Usage: dsh::cli::spec <name>'
    return $?
  fi
  local spec="$1"
  _dsh_private_cli_valid_spec "$spec" || {
    _dsh_private_cli_fail 'dsh::cli: invalid spec name: %1$s' "$spec"
    return $?
  }
  _dsh_private_cli_reset_spec "$spec"
  _dsh_private_cli_order[$spec]=''
  _dsh_private_cli_mutex[$spec]=''
  DSH_CLI_REMAINING=()
  return 0
}

# Public: declare a boolean option.
dsh::cli::flag() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_cli_help flag
    return $?
  fi
  if (( $# < 2 )); then
    _dsh_private_cli_fail 'Usage: dsh::cli::flag <spec> <name> [options]'
    return $?
  fi
  _dsh_private_cli_register flag "$1" "$2" "${@:3}"
}

# Public: declare an option that requires a value.
dsh::cli::value() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_cli_help value
    return $?
  fi
  if (( $# < 2 )); then
    _dsh_private_cli_fail 'Usage: dsh::cli::value <spec> <name> [options]'
    return $?
  fi
  _dsh_private_cli_register value "$1" "$2" "${@:3}"
}

# Public: declare an option with an optional value.
dsh::cli::optional_value() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_cli_help optional_value
    return $?
  fi
  if (( $# < 2 )); then
    _dsh_private_cli_fail 'Usage: dsh::cli::optional_value <spec> <name> [options]'
    return $?
  fi
  _dsh_private_cli_register optional_value "$1" "$2" "${@:3}"
}

# Public: declare a mutually exclusive group.
dsh::cli::mutex() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_cli_help mutex
    return $?
  fi
  if (( $# < 3 )); then
    _dsh_private_cli_fail 'dsh::cli::mutex requires a spec and at least two names'
    return $?
  fi
  local spec="$1" name group
  _dsh_private_cli_ensure_spec "$spec" || return $?
  for name in "${@:2}"; do
    if [[ -z "${_dsh_private_cli_kind[$spec:$name]+x}" ]]; then
      _dsh_private_cli_fail 'dsh::cli: option not declared: %1$s' "$name"
      return $?
    fi
  done
  group="$*"
  if [[ -z "${_dsh_private_cli_mutex[$spec]:-}" ]]; then
    _dsh_private_cli_mutex[$spec]="$group"
  else
    _dsh_private_cli_mutex[$spec]+="|$group"
  fi
  return 0
}

# Public: print a generated help table for a spec.
dsh::cli::help() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_cli_help help
    return $?
  fi
  local spec="${1:-}"
  if [[ -z "$spec" ]] || [[ -z "${_dsh_private_cli_order[$spec]+x}" ]]; then
    _dsh_private_cli_fail 'dsh::cli: unknown spec: %1$s' "${spec:-<empty>}"
    return $?
  fi
  local name key kind short desc label
  dsh::i18n::t 'Usage: %1$s [options] [-- <passthrough...>]' "$spec"
  printf '\n'
  # shellcheck disable=SC2206
  local -a order=(${_dsh_private_cli_order[$spec]})
  for name in "${order[@]}"; do
    key="$spec:$name"
    kind="${_dsh_private_cli_kind[$key]}"
    short="${_dsh_private_cli_shortname[$key]:-}"
    if [[ "$kind" == value ]]; then
      label="    --$name VALUE"
    elif [[ "$kind" == optional_value ]]; then
      label="    --$name [VALUE]"
    else
      label="    --$name"
    fi
    if [[ -n "$short" ]]; then
      label="-$short, ${label#    }"
    fi
    desc="$(dsh::i18n::t -n "${_dsh_private_cli_helptxt[$key]:-}")"
    printf '  %-26s %s\n' "$label" "$desc"
  done
  return 0
}

_dsh_private_cli_check_value() {
  local check="$1" name="$2" value="$3"
  [[ -n "$check" ]] || return 0
  if ! declare -F "$check" >/dev/null 2>&1; then
    _dsh_private_cli_fail 'dsh::cli: check function not found: %1$s' "$check"
    return $?
  fi
  if ! "$check" "$value"; then
    _dsh_private_cli_fail 'dsh::cli: invalid value for --%1$s: %2$s' "$name" "$value"
    return $?
  fi
  return 0
}

_dsh_private_cli_validate_group() {
  local spec="$1" group="$2" name key count=0 names=''
  for name in $group; do
    key="$spec:$name"
    if [[ -n "${_dsh_private_cli_seen[$key]:-}" ]]; then
      count=$((count + 1))
      if [[ -n "$names" ]]; then
        names+=" "
      fi
      names+="--$name"
    fi
  done
  if (( count > 1 )); then
    _dsh_private_cli_fail 'dsh::cli: mutually exclusive options: %1$s' "$names"
    return $?
  fi
  return 0
}

# Public: parse arguments by spec.
dsh::cli::run() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_cli_help run
    return $?
  fi
  local spec="${1:-}"
  if (( $# >= 1 )); then
    shift
  fi
  if [[ -z "$spec" ]] || [[ -z "${_dsh_private_cli_order[$spec]+x}" ]]; then
    _dsh_private_cli_fail 'dsh::cli: unknown spec: %1$s' "${spec:-<empty>}"
    return $?
  fi

  DSH_CLI_REMAINING=()
  local key='' name token kind check
  local -a order=()
  # shellcheck disable=SC2206
  order=(${_dsh_private_cli_order[$spec]})
  for name in "${order[@]}"; do
    unset "_dsh_private_cli_seen[$spec:$name]"
  done

  while (( $# )); do
    token="$1"
    case "$token" in
      --)
        DSH_CLI_REMAINING+=("${@:2}")
        break
        ;;
      -h|--h|--help)
        dsh::cli::help "$spec"
        return "$DSH_RC_USAGE"
        ;;
      --*)
        name="${token#--}"
        key="$spec:$name"
        if [[ -z "${_dsh_private_cli_kind[$key]+x}" ]]; then
          DSH_CLI_REMAINING+=("$token")
          shift
          continue
        fi
        kind="${_dsh_private_cli_kind[$key]}"
        _dsh_private_cli_seen[$key]=1
        if [[ "$kind" == flag ]]; then
          _dsh_private_cli_write "${_dsh_private_cli_into[$key]}" true
          shift
          continue
        fi
        if (( $# < 2 )) || [[ "$2" == --* ]]; then
          if [[ "$kind" == optional_value ]]; then
            _dsh_private_cli_write "${_dsh_private_cli_into[$key]}" "${_dsh_private_cli_default[$key]}"
            shift
            continue
          fi
          _dsh_private_cli_fail 'dsh::cli: missing value for --%1$s' "$name"
          return $?
        fi
        check="${_dsh_private_cli_check[$key]}"
        _dsh_private_cli_check_value "$check" "$name" "$2" || return $?
        _dsh_private_cli_write "${_dsh_private_cli_into[$key]}" "$2"
        shift 2
        ;;
      -*)
        name="${token#-}"
        key="$spec:${_dsh_private_cli_byname[$spec:$name]:-}"
        if [[ -z "${_dsh_private_cli_byname[$spec:$name]+x}" ]]; then
          DSH_CLI_REMAINING+=("$token")
          shift
          continue
        fi
        _dsh_private_cli_seen[$key]=1
        kind="${_dsh_private_cli_kind[$key]}"
        name="${_dsh_private_cli_byname[$spec:$name]}"
        if [[ "$kind" == flag ]]; then
          _dsh_private_cli_write "${_dsh_private_cli_into[$key]}" true
          shift
          continue
        fi
        if (( $# < 2 )) || [[ "$2" == --* ]]; then
          if [[ "$kind" == optional_value ]]; then
            _dsh_private_cli_write "${_dsh_private_cli_into[$key]}" "${_dsh_private_cli_default[$key]}"
            shift
            continue
          fi
          _dsh_private_cli_fail 'dsh::cli: missing value for -%1$s' "$name"
          return $?
        fi
        check="${_dsh_private_cli_check[$key]}"
        _dsh_private_cli_check_value "$check" "$name" "$2" || return $?
        _dsh_private_cli_write "${_dsh_private_cli_into[$key]}" "$2"
        shift 2
        ;;
      *)
        DSH_CLI_REMAINING+=("$token")
        shift
        ;;
    esac
  done

  local group
  for name in "${order[@]}"; do
    key="$spec:$name"
    if [[ "${_dsh_private_cli_required[$key]}" == 1 ]] \
      && [[ -z "${_dsh_private_cli_seen[$key]:-}" ]]; then
      _dsh_private_cli_fail 'dsh::cli: missing required option: --%1$s' "$name"
      return $?
    fi
  done

  if [[ -n "${_dsh_private_cli_mutex[$spec]:-}" ]]; then
    local IFS='|'
    # shellcheck disable=SC2206
    local -a groups=(${_dsh_private_cli_mutex[$spec]})
    unset IFS
    for group in "${groups[@]}"; do
      _dsh_private_cli_validate_group "$spec" "$group" || return $?
    done
  fi
  return 0
}

# Public: append unrecognised arguments to a caller-owned array.
dsh::cli::remaining_append() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_cli_help remaining_append
    return $?
  fi
  if (( $# != 1 )) || ! _dsh_private_cli_valid_var "$1"; then
    _dsh_private_cli_fail 'Usage: dsh::cli::remaining_append <array-name>'
    return $?
  fi
  local -n _dsh_private_cli_target="$1"
  _dsh_private_cli_target+=("${DSH_CLI_REMAINING[@]}")
  return 0
}
