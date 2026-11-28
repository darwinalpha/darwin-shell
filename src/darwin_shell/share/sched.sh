#!/usr/bin/env bash
# darwin-shell sched: structured scheduling built on process primitives.
# flat and grouped delegate concurrency to process.sh; nested is a serial
# outer/middle/inner loop with layered limits and scope-scoped circuit breaking.
# This module never changes shell options, installs a trap, or exits.

# Dependencies are loaded before the guard so a failed dependency is retryable
# on the next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_sched_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_sched_self%/*}/i18n.sh" || return $?
    unset _dsh_private_sched_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_sched_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_sched_self%/*}/core.sh" || return $?
    unset _dsh_private_sched_self
  fi
fi
if ! declare -F dsh::process::parallel >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use process || return $?
  else
    _dsh_private_sched_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_sched_self%/*}/process.sh" || return $?
    unset _dsh_private_sched_self
  fi
fi

if [[ -n "${_dsh_private_sched_sourced:-}" ]]; then
  return 0
fi
_dsh_private_sched_sourced=1
readonly _dsh_private_sched_sourced

_dsh_private_sched_help() {
  dsh::i18n::t 'Usage: dsh::sched::run --mode flat|grouped|nested --handler FN [options]'
  printf '\n'
  dsh::i18n::t 'Schedule structured tasks; flat and grouped delegate concurrency to dsh::process::parallel.'
}

# Nameref targets are validated: a private-prefixed target could resolve back
# into this module and shadow the caller's own variable.
_dsh_private_sched_safe_var() {
  local name="${1:-}"
  [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  case "$name" in
    BASH_ENV|ENV|IFS|PATH|PS4|SHELLOPTS|SECONDS|_dsh_private_sched_*) return 1 ;;
  esac
  return 0
}

# Comma-separated rc membership. IFS is local so the caller's shell state
# survives even when the list is malformed.
_dsh_private_sched_in_list() {
  local rc="$1" codes="$2" item
  [[ -n "$codes" ]] || return 1
  local IFS=','
  for item in $codes; do
    [[ "$item" == "$rc" ]] && return 0
  done
  return 1
}

_dsh_private_sched_check_uint() {
  [[ "$2" =~ ^[0-9]+$ ]] || {
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::sched: %1$s requires a non-negative integer: %2$s' "$1" "$2"
    return $?
  }
  return 0
}

# One group, executed inside the subshell created by process::parallel. The
# handler and hook names live in run's locals and stay visible through bash
# dynamic scope.
_dsh_private_sched_group_runner() {
  local _dsh_private_sched_id="$1" _dsh_private_sched_group="$2"
  if [[ -n "$_dsh_private_sched_on_group_start" ]]; then
    "$_dsh_private_sched_on_group_start" "$_dsh_private_sched_group" || true
  fi
  "$_dsh_private_sched_handler" "$_dsh_private_sched_group"
  local _dsh_private_sched_rc=$?
  if [[ -n "$_dsh_private_sched_on_group_end" ]]; then
    "$_dsh_private_sched_on_group_end" "$_dsh_private_sched_group" || true
  fi
  return "$_dsh_private_sched_rc"
}

# Serial nested loop. All state lives in run's private locals (dynamic scope),
# so no module-level globals are created at source time or during execution.
_dsh_private_sched_nested() {
  local _dsh_private_sched_outer='' _dsh_private_sched_middle='' _dsh_private_sched_inner=''
  local _dsh_private_sched_outer_count=0 _dsh_private_sched_middle_count=0
  local _dsh_private_sched_inner_count=0 _dsh_private_sched_middle_fail=0
  local _dsh_private_sched_outer_run=0 _dsh_private_sched_middle_run=0
  local _dsh_private_sched_rc=0 _dsh_private_sched_output=''
  local -a _dsh_private_sched_inners=()

  while IFS= read -r _dsh_private_sched_outer || [[ -n "$_dsh_private_sched_outer" ]]; do
    [[ -n "$_dsh_private_sched_outer" ]] || continue
    # Counters count executed items only, so a skipped branch does not consume
    # a limit slot.
    if (( _dsh_private_sched_limit_outer > 0 &&
          _dsh_private_sched_outer_count >= _dsh_private_sched_limit_outer )); then
      break
    fi
    _dsh_private_sched_middle_count=0
    _dsh_private_sched_outer_run=0

    while IFS= read -r _dsh_private_sched_middle || [[ -n "$_dsh_private_sched_middle" ]]; do
      [[ -n "$_dsh_private_sched_middle" ]] || continue
      if (( _dsh_private_sched_limit_middle > 0 &&
            _dsh_private_sched_middle_count >= _dsh_private_sched_limit_middle )); then
        break
      fi
      _dsh_private_sched_inner_count=0
      _dsh_private_sched_middle_fail=0
      _dsh_private_sched_middle_run=0
      _dsh_private_sched_inners=()

      if [[ -n "$_dsh_private_sched_inner_provider" ]]; then
        # Capture is deliberate: it lets a failing provider skip only this
        # middle instead of silently producing an empty branch.
        if ! _dsh_private_sched_output=$("$_dsh_private_sched_inner_provider" \
             "$_dsh_private_sched_outer" "$_dsh_private_sched_middle"); then
          continue
        fi
        while IFS= read -r _dsh_private_sched_inner || [[ -n "$_dsh_private_sched_inner" ]]; do
          [[ -n "$_dsh_private_sched_inner" ]] &&
            _dsh_private_sched_inners+=("$_dsh_private_sched_inner")
        done <<< "$_dsh_private_sched_output"
      else
        while IFS= read -r _dsh_private_sched_inner || [[ -n "$_dsh_private_sched_inner" ]]; do
          [[ -n "$_dsh_private_sched_inner" ]] &&
            _dsh_private_sched_inners+=("$_dsh_private_sched_inner")
        done < "$_dsh_private_sched_items"
      fi

      for _dsh_private_sched_inner in "${_dsh_private_sched_inners[@]}"; do
        if (( _dsh_private_sched_limit_inner > 0 &&
              _dsh_private_sched_inner_count >= _dsh_private_sched_limit_inner )); then
          break
        fi
        if (( _dsh_private_sched_max_failures > 0 &&
              _dsh_private_sched_middle_fail >= _dsh_private_sched_max_failures )); then
          break
        fi
        _dsh_private_sched_rc=0
        # A subshell keeps handler behaviour identical to flat/grouped modes.
        ( "$_dsh_private_sched_handler" \
            "$_dsh_private_sched_outer" "$_dsh_private_sched_middle" \
            "$_dsh_private_sched_inner" ) || _dsh_private_sched_rc=$?
        _dsh_private_sched_inner_count=$((_dsh_private_sched_inner_count + 1))
        _dsh_private_sched_total=$((_dsh_private_sched_total + 1))
        if (( _dsh_private_sched_rc == 0 )); then
          _dsh_private_sched_ok=$((_dsh_private_sched_ok + 1))
        elif _dsh_private_sched_in_list \
             "$_dsh_private_sched_rc" "$_dsh_private_sched_skip_codes"; then
          _dsh_private_sched_skip=$((_dsh_private_sched_skip + 1))
        else
          _dsh_private_sched_fail=$((_dsh_private_sched_fail + 1))
          _dsh_private_sched_middle_fail=$((_dsh_private_sched_middle_fail + 1))
        fi
        _dsh_private_sched_middle_run=1
      done

      if (( _dsh_private_sched_middle_run )); then
        _dsh_private_sched_middle_count=$((_dsh_private_sched_middle_count + 1))
        _dsh_private_sched_outer_run=1
      fi
    done < "$_dsh_private_sched_middles"

    if (( _dsh_private_sched_outer_run )); then
      _dsh_private_sched_outer_count=$((_dsh_private_sched_outer_count + 1))
    fi
  done < "$_dsh_private_sched_outers"
}

# Public: run a scheduler mode. Statistics are returned through --into only;
# total is task count in flat/nested and group count in grouped mode.
dsh::sched::run() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_sched_help
    return $?
  fi
  local _dsh_private_sched_mode='' _dsh_private_sched_items=''
  local _dsh_private_sched_groups='' _dsh_private_sched_outers=''
  local _dsh_private_sched_middles='' _dsh_private_sched_handler=''
  local _dsh_private_sched_inner_provider='' _dsh_private_sched_on_group_start=''
  local _dsh_private_sched_on_group_end='' _dsh_private_sched_into=''
  local _dsh_private_sched_max_parallel=1 _dsh_private_sched_skip_codes=''
  local _dsh_private_sched_max_failures=0
  local _dsh_private_sched_limit_outer=0 _dsh_private_sched_limit_middle=0
  local _dsh_private_sched_limit_inner=0

  while (( $# )); do
    case "$1" in
      --mode|--items|--groups|--outers|--middles|--handler|--inner-provider)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::sched: %1$s requires a value' "$1"
          return $?
        fi
        case "$1" in
          --mode) _dsh_private_sched_mode="$2" ;;
          --items) _dsh_private_sched_items="$2" ;;
          --groups) _dsh_private_sched_groups="$2" ;;
          --outers) _dsh_private_sched_outers="$2" ;;
          --middles) _dsh_private_sched_middles="$2" ;;
          --handler) _dsh_private_sched_handler="$2" ;;
          --inner-provider) _dsh_private_sched_inner_provider="$2" ;;
        esac
        shift 2
        ;;
      --on-group-start|--on-group-end|--skip-codes|--into)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::sched: %1$s requires a value' "$1"
          return $?
        fi
        case "$1" in
          --on-group-start) _dsh_private_sched_on_group_start="$2" ;;
          --on-group-end) _dsh_private_sched_on_group_end="$2" ;;
          --skip-codes) _dsh_private_sched_skip_codes="$2" ;;
          --into) _dsh_private_sched_into="$2" ;;
        esac
        shift 2
        ;;
      --max-parallel|--max-failures|--limit-outer|--limit-middle|--limit-inner)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::sched: %1$s requires a value' "$1"
          return $?
        fi
        _dsh_private_sched_check_uint "$1" "$2" || return $?
        case "$1" in
          --max-parallel) _dsh_private_sched_max_parallel="$2" ;;
          --max-failures) _dsh_private_sched_max_failures="$2" ;;
          --limit-outer) _dsh_private_sched_limit_outer="$2" ;;
          --limit-middle) _dsh_private_sched_limit_middle="$2" ;;
          --limit-inner) _dsh_private_sched_limit_inner="$2" ;;
        esac
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::sched: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  case "$_dsh_private_sched_mode" in
    flat|grouped|nested) ;;
    *)
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::sched::run: --mode must be flat, grouped or nested: %1$s' \
        "${_dsh_private_sched_mode:-<empty>}"
      return $?
      ;;
  esac
  if [[ -z "$_dsh_private_sched_handler" ]] ||
     ! declare -F "$_dsh_private_sched_handler" >/dev/null 2>&1; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::sched::run: --handler is not a function: %1$s' "$_dsh_private_sched_handler"
    return $?
  fi
  if [[ -n "$_dsh_private_sched_into" ]] &&
     ! _dsh_private_sched_safe_var "$_dsh_private_sched_into"; then
    dsh::core::fail "$DSH_RC_USAGE" \
      'dsh::sched::run: --into requires a safe variable name: %1$s' "$_dsh_private_sched_into"
    return $?
  fi

  local _dsh_private_sched_file
  case "$_dsh_private_sched_mode" in
    flat)
      [[ -n "$_dsh_private_sched_items" ]] || {
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::sched::run: flat mode requires --items'
        return $?
      }
      ;;
    grouped)
      [[ -n "$_dsh_private_sched_groups" ]] || {
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::sched::run: grouped mode requires --groups'
        return $?
      }
      ;;
    nested)
      [[ -n "$_dsh_private_sched_outers" && -n "$_dsh_private_sched_middles" ]] || {
        dsh::core::fail "$DSH_RC_USAGE" \
          'dsh::sched::run: nested mode requires --outers and --middles'
        return $?
      }
      [[ -n "$_dsh_private_sched_items" || -n "$_dsh_private_sched_inner_provider" ]] || {
        dsh::core::fail "$DSH_RC_USAGE" \
          'dsh::sched::run: nested mode requires --items or --inner-provider'
        return $?
      }
      if [[ -n "$_dsh_private_sched_inner_provider" ]] &&
         ! declare -F "$_dsh_private_sched_inner_provider" >/dev/null 2>&1; then
        dsh::core::fail "$DSH_RC_USAGE" \
          'dsh::sched::run: --inner-provider is not a function: %1$s' \
          "$_dsh_private_sched_inner_provider"
        return $?
      fi
      ;;
  esac
  for _dsh_private_sched_file in \
      "$_dsh_private_sched_items" "$_dsh_private_sched_groups" \
      "$_dsh_private_sched_outers" "$_dsh_private_sched_middles"; do
    [[ -n "$_dsh_private_sched_file" ]] || continue
    [[ -f "$_dsh_private_sched_file" ]] || {
      dsh::core::fail "$DSH_RC_USAGE" \
        'dsh::sched::run: input file not found: %1$s' "$_dsh_private_sched_file"
      return $?
    }
  done

  if [[ "$_dsh_private_sched_mode" == flat || "$_dsh_private_sched_mode" == grouped ]]; then
    local -a _dsh_private_sched_args=()
    if [[ "$_dsh_private_sched_mode" == flat ]]; then
      _dsh_private_sched_args=(--tasks "$_dsh_private_sched_items" \
        --handler "$_dsh_private_sched_handler")
    else
      _dsh_private_sched_args=(--tasks "$_dsh_private_sched_groups" \
        --handler _dsh_private_sched_group_runner)
    fi
    if (( _dsh_private_sched_max_parallel > 0 )); then
      _dsh_private_sched_args+=(--max-parallel "$_dsh_private_sched_max_parallel")
    fi
    if [[ -n "$_dsh_private_sched_skip_codes" ]]; then
      _dsh_private_sched_args+=(--skip-codes "$_dsh_private_sched_skip_codes")
    fi
    if (( _dsh_private_sched_max_failures > 0 )); then
      _dsh_private_sched_args+=(--max-failures "$_dsh_private_sched_max_failures")
    fi
    if [[ -n "$_dsh_private_sched_into" ]]; then
      _dsh_private_sched_args+=(--into "$_dsh_private_sched_into")
    fi
    dsh::process::parallel "${_dsh_private_sched_args[@]}"
    return $?
  fi

  local _dsh_private_sched_total=0 _dsh_private_sched_ok=0
  local _dsh_private_sched_skip=0 _dsh_private_sched_fail=0
  _dsh_private_sched_nested
  if [[ -n "$_dsh_private_sched_into" ]]; then
    local -n _dsh_private_sched_ref="$_dsh_private_sched_into"
    _dsh_private_sched_ref=([total]="$_dsh_private_sched_total" \
      [ok]="$_dsh_private_sched_ok" [skip]="$_dsh_private_sched_skip" \
      [fail]="$_dsh_private_sched_fail")
  fi
  (( _dsh_private_sched_fail > 0 )) && return "$DSH_RC_FAILURE"
  return "$DSH_RC_OK"
}
