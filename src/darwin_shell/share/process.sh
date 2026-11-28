#!/usr/bin/env bash
# darwin-shell process: bounded concurrency, timeouts and process lifecycle.
# This module never changes the caller's shell options, never installs a trap,
# and never exits. Child processes run in subshells where isolation is needed;
# results cross the process boundary through rc files, not shell variables.

# Dependencies sit below the guard so a failed dependency is retryable on the
# next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_process_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_process_self%/*}/i18n.sh" || return $?
    unset _dsh_private_process_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_process_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_process_self%/*}/core.sh" || return $?
    unset _dsh_private_process_self
  fi
fi
if ! declare -F dsh::file::temp_dir >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use file || return $?
  else
    _dsh_private_process_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_process_self%/*}/file.sh" || return $?
    unset _dsh_private_process_self
  fi
fi

if [[ -n "${_dsh_private_process_sourced:-}" ]]; then
  return 0
fi
_dsh_private_process_sourced=1
readonly _dsh_private_process_sourced

_dsh_private_process_help() {
  case "${1:-}" in
    parallel)
      dsh::i18n::t 'Usage: dsh::process::parallel --tasks FILE --handler FN [--max-parallel N] [--into VAR]'
      printf '\n'
      dsh::i18n::t 'Run tasks with bounded concurrency; hand the caller a stats associative array.'
      ;;
    run_timeout)
      dsh::i18n::t 'Usage: dsh::process::run_timeout <seconds> [--kill-after SEC] -- <cmd> [args...]'
      printf '\n'
      dsh::i18n::t 'Run a command under a timeout; return 124 when it expires.'
      ;;
    spawn)
      dsh::i18n::t 'Usage: dsh::process::spawn [--pid-into VAR] -- <cmd> [args...]'
      printf '\n'
      dsh::i18n::t 'Start a background command and hand its PID to the caller.'
      ;;
    alive)
      dsh::i18n::t 'Usage: dsh::process::alive <pid>'
      printf '\n'
      dsh::i18n::t 'Return 0 when <pid> exists, 1 otherwise. No output.'
      ;;
    stop)
      dsh::i18n::t 'Usage: dsh::process::stop <pid> [--grace SEC] [--kill-after SEC]'
      printf '\n'
      dsh::i18n::t 'Send TERM, wait, then KILL if still alive. Never installs a trap.'
      ;;
    *)
      dsh::i18n::t 'dsh::process: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

_dsh_private_process_safe_var() {
  local name="${1:-}"
  [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
  case "$name" in
    BASH_ENV|ENV|IFS|PATH|PS4|SHELLOPTS|SECONDS|_dsh_private_process_*) return 1 ;;
  esac
  return 0
}

# Comma-separated list membership. IFS is a local variable so the caller's
# shell state survives even when the list is malformed.
_dsh_private_process_in_list() {
  local rc="$1" codes="$2" item
  [[ -n "$codes" ]] || return 1
  local IFS=','
  for item in $codes; do
    [[ "$item" == "$rc" ]] && return 0
  done
  return 1
}

# Collect every finished rc file. Called from parallel, whose local counters
# are visible through bash dynamic scope; no globals are exported.
_dsh_private_process_collect_rc() {
  local dir="$1" skip_codes="$2" max_failures="$3" file rc
  for file in "$dir"/*.rc; do
    [[ -f "$file" ]] || continue
    rc="$(<"$file")"
    rm -f -- "$file"
    total=$((total + 1))
    if (( rc == 0 )); then
      ok=$((ok + 1))
    elif _dsh_private_process_in_list "$rc" "$skip_codes"; then
      skip=$((skip + 1))
    else
      fail=$((fail + 1))
    fi
    if (( max_failures > 0 && fail >= max_failures )); then
      stop=1
    fi
  done
}

# Public: run a flat task list with bounded concurrency. Every task runs in a
# subshell, including at max-parallel=1, so handler behaviour does not depend
# on the concurrency setting. Statistics are returned through --into only.
dsh::process::parallel() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_process_help parallel
    return $?
  fi
  local tasks_file='' handler='' max_parallel=1 skip_codes='' max_failures=0 into=''
  while (( $# )); do
    case "$1" in
      --tasks|--handler|--max-parallel|--skip-codes|--max-failures|--into)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::process: %1$s requires a value' "$1"
          return $?
        fi
        case "$1" in
          --tasks) tasks_file="$2" ;;
          --handler) handler="$2" ;;
          --max-parallel) max_parallel="$2" ;;
          --skip-codes) skip_codes="$2" ;;
          --max-failures) max_failures="$2" ;;
          --into) into="$2" ;;
        esac
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::process: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  if [[ -z "$tasks_file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::parallel: --tasks requires a file'
    return $?
  fi
  if [[ ! -f "$tasks_file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::parallel: tasks file not found: %1$s' "$tasks_file"
    return $?
  fi
  if [[ -z "$handler" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::parallel: --handler requires a function name'
    return $?
  fi
  if ! declare -F "$handler" >/dev/null 2>&1; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::parallel: handler is not a function: %1$s' "$handler"
    return $?
  fi
  if [[ ! "$max_parallel" =~ ^[0-9]+$ ]] || (( max_parallel < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::parallel: --max-parallel requires a positive integer: %1$s' "$max_parallel"
    return $?
  fi
  if [[ ! "$max_failures" =~ ^[0-9]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::parallel: --max-failures requires a non-negative integer: %1$s' "$max_failures"
    return $?
  fi
  if [[ -n "$into" ]] && ! _dsh_private_process_safe_var "$into"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process: --into requires a safe variable name: %1$s' "$into"
    return $?
  fi

  local dir
  dir="$(dsh::file::temp_dir darwin-process)" || return $?
  local total=0 ok=0 skip=0 fail=0 stop=0
  local task_id=0 task running=0
  local -a pids=()

  while IFS= read -r task || [[ -n "$task" ]]; do
    [[ -n "$task" ]] || continue
    (( stop )) && break
    if (( running >= max_parallel )); then
      wait -n 2>/dev/null || true
      running=$((running - 1))
      _dsh_private_process_collect_rc "$dir" "$skip_codes" "$max_failures"
      # A stop condition observed while reaping must prevent the next spawn.
      (( stop )) && break
    fi
    task_id=$((task_id + 1))
    (
      local rc=0
      "$handler" "$task_id" "$task" || rc=$?
      printf '%s\n' "$rc" > "$dir/${task_id}.rc"
    ) &
    pids+=("$!")
    running=$((running + 1))
  done < "$tasks_file"

  local pid
  for pid in "${pids[@]}"; do
    wait "$pid" 2>/dev/null || true
  done
  _dsh_private_process_collect_rc "$dir" "$skip_codes" "$max_failures"
  rm -rf -- "$dir"

  if [[ -n "$into" ]]; then
    local -n _dsh_private_process_ref="$into"
    _dsh_private_process_ref=([total]="$total" [ok]="$ok" [skip]="$skip" [fail]="$fail")
  fi

  (( fail > 0 )) && return "$DSH_RC_FAILURE"
  return "$DSH_RC_OK"
}

# Public: run a command under a timeout. Arguments are passed through as an
# argv array; no shell string is built from them.
dsh::process::run_timeout() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_process_help run_timeout
    return $?
  fi
  if (( $# < 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::run_timeout: missing <seconds>'
    return $?
  fi
  if [[ ! "$1" =~ ^[0-9]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::run_timeout: invalid seconds: %1$s' "$1"
    return $?
  fi
  local seconds="$1" kill_after=30
  shift
  while (( $# )) && [[ "$1" == --* ]] && [[ "$1" != -- ]]; do
    case "$1" in
      --kill-after)
        if (( $# < 2 )) || [[ ! "$2" =~ ^[0-9]+$ ]]; then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::run_timeout: --kill-after requires a non-negative integer: %1$s' "${2:-}"
          return $?
        fi
        kill_after="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::process: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if [[ "${1:-}" != "--" ]] || (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::run_timeout: missing command after --'
    return $?
  fi
  shift
  local -a command=("$@")

  local bin
  if ! bin="$(dsh::core::tool timeout 2>/dev/null)"; then
    case "${DARWIN_SH_PROCESS_BEST_EFFORT:-0}" in
      1|true|TRUE|yes|YES|on|ON)
        dsh::core::warn_once 'process-no-timeout' \
          'dsh::process: timeout command unavailable; execution is not bounded'
        "${command[@]}"
        return $?
        ;;
    esac
    dsh::core::fail "$DSH_RC_TRANSIENT" 'dsh::process: timeout command unavailable; execution is not bounded'
    return $?
  fi
  # Some coreutils timeout builds treat a trailing -- as the command name.
  "$bin" --kill-after="$kill_after" "$seconds" "${command[@]}"
  return $?
}

# Public: start a command in the background and hand its PID to the caller.
dsh::process::spawn() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_process_help spawn
    return $?
  fi
  local pid_var=''
  while (( $# )) && [[ "$1" == --* ]] && [[ "$1" != -- ]]; do
    case "$1" in
      --pid-into)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::process: --pid-into requires a value'
          return $?
        fi
        pid_var="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::process: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if [[ "${1:-}" != "--" ]] || (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::spawn: missing command after --'
    return $?
  fi
  if [[ -n "$pid_var" ]] && ! _dsh_private_process_safe_var "$pid_var"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::spawn: --pid-into requires a safe variable name: %1$s' "$pid_var"
    return $?
  fi
  shift
  "${@}" &
  # Private-prefixed name: --pid-into rejects this prefix, so the nameref
  # cannot resolve back here and shadow the caller's target variable.
  local _dsh_private_process_pid=$!
  if [[ -n "$pid_var" ]]; then
    local -n _dsh_private_process_ref="$pid_var"
    _dsh_private_process_ref="$_dsh_private_process_pid"
  fi
  return 0
}

# Public: liveness probe with no output.
dsh::process::alive() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_process_help alive
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::alive: expected <pid>'
    return $?
  fi
  if [[ ! "$1" =~ ^[0-9]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::alive: invalid pid: %1$s' "$1"
    return $?
  fi
  kill -0 "$1" 2>/dev/null
}

# Public: TERM the process, wait up to grace seconds, then KILL if requested
# and still alive. Polling is intentional here: the target may not be a child
# of this shell, so wait(2) cannot observe it.
dsh::process::stop() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_process_help stop
    return $?
  fi
  if (( $# < 1 )) || [[ "$1" == --* ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::stop: expected <pid>'
    return $?
  fi
  if [[ ! "$1" =~ ^[0-9]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::stop: invalid pid: %1$s' "$1"
    return $?
  fi
  local pid="$1" grace=5 kill_after=2
  shift
  while (( $# )); do
    case "$1" in
      --grace|--kill-after)
        if (( $# < 2 )) || [[ ! "$2" =~ ^[0-9]+$ ]]; then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::process::stop: %1$s requires a non-negative integer: %2$s' "$1" "${2:-}"
          return $?
        fi
        [[ "$1" == --grace ]] && grace="$2" || kill_after="$2"
        shift 2
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::process: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done

  if ! dsh::process::alive "$pid"; then
    return 0
  fi
  kill -TERM "$pid" 2>/dev/null || true
  local i
  for (( i = 0; i < grace * 10; i++ )); do
    dsh::process::alive "$pid" || return 0
    sleep 0.1
  done
  if (( kill_after > 0 )); then
    kill -KILL "$pid" 2>/dev/null || true
    for (( i = 0; i < kill_after * 10; i++ )); do
      dsh::process::alive "$pid" || return 0
      sleep 0.1
    done
  fi
  return "$DSH_RC_FAILURE"
}
