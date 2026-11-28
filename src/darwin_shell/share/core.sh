#!/usr/bin/env bash
# darwin-shell core: environment defaults, error contract, tool resolution and
# dry-run. This module does not load modules (bootstrap does) and does not
# parse .env, colorize output or do file operations.
# All user-facing text is an English msgid rendered through i18n.sh.

# i18n is the only dependency and sits below this module. Load it before the
# guard so a failed dependency is retryable on the next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_core_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_core_self%/*}/i18n.sh" || return $?
  fi
fi

if [[ -n "${_dsh_private_core_sourced:-}" ]]; then
  return 0
fi
_dsh_private_core_sourced=1
readonly _dsh_private_core_sourced

# Exit codes shared by every module. Sourced libraries must never exit on
# behalf of the caller, so callers use these codes in return statements.
readonly DSH_RC_OK=0
readonly DSH_RC_FAILURE=1
readonly DSH_RC_USAGE=2
readonly DSH_RC_TRANSIENT=3
readonly DSH_RC_AUTH=4
readonly DSH_RC_SKIP=5
readonly DSH_RC_EXISTS=6
readonly DSH_RC_LOCK_BUSY=7
readonly DSH_RC_TIMEOUT=124
readonly DSH_RC_INTERRUPT=130

# Environment defaults. Only variables that are unset are initialized.
: "${DARWIN_SH_DRY_RUN:=0}"
: "${DARWIN_SH_TOOL_TIMEOUT_SECONDS:=5}"

declare -gA _dsh_private_core_warned=()
declare -gA _dsh_private_core_tools=(
  [jq]='jq'
  [flock]='flock'
  [timeout]='timeout gtimeout'
  [python]='python3 python'
  [date]='date gdate'
  [sha256]='sha256sum shasum'
)

_dsh_private_core_help() {
  case "${1:-}" in
    fail)
      dsh::i18n::t 'Usage: dsh::core::fail <code> <msgid> [args...]'
      printf '\n'
      dsh::i18n::t 'Write a diagnostic to stderr and return <code>. Never exits.'
      ;;
    have_cmd)
      dsh::i18n::t 'Usage: dsh::core::have_cmd <command>'
      printf '\n'
      dsh::i18n::t 'Return 0 when <command> is available, 1 otherwise. No output.'
      ;;
    require_cmd)
      dsh::i18n::t 'Usage: dsh::core::require_cmd <command>...'
      printf '\n'
      dsh::i18n::t 'Return 0 when all commands exist; otherwise fail with code 2.'
      ;;
    tool)
      dsh::i18n::t 'Usage: dsh::core::tool <logical-name>'
      printf '\n'
      dsh::i18n::t 'Print the command implementing <logical-name>. Candidates are tried in order;'
      dsh::i18n::t 'DARWIN_SH_TOOL_<NAME> (uppercase) overrides the chain. Returns 3 when none exist.'
      ;;
    warn_once)
      dsh::i18n::t 'Usage: dsh::core::warn_once <key> <msgid> [args...]'
      printf '\n'
      dsh::i18n::t 'Emit a stderr warning once per key. Used for explicit degradation paths.'
      ;;
    dry_run)
      dsh::i18n::t 'Usage: dsh::core::dry_run'
      printf '\n'
      dsh::i18n::t 'Return 0 when DARWIN_SH_DRY_RUN is truthy, 1 otherwise. No output.'
      ;;
    *)
      dsh::i18n::t 'dsh::core: no help for %1$s' "${1:-<empty>}" >&2
      return 2
      ;;
  esac
}

# Public: report an error without terminating the caller. The message is an
# English msgid plus positional values; never exits.
dsh::core::fail() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_core_help fail
    return $?
  fi
  local code="${1:-$DSH_RC_FAILURE}"
  if [[ ! "$code" =~ ^[0-9]+$ ]]; then
    dsh::i18n::t 'dsh::core::fail: invalid code: %1$s' "$code" >&2
    return "$DSH_RC_USAGE"
  fi
  shift
  local rendered
  rendered="$(dsh::i18n::t -n "$@")"
  dsh::i18n::t 'dsh: error: %1$s' "$rendered" >&2
  return "$code"
}

# Public: silent availability probe (no external process is spawned).
dsh::core::have_cmd() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_core_help have_cmd
    return $?
  fi
  local cmd="${1:-}"
  [[ -n "$cmd" ]] || return 1
  command -v -- "$cmd" >/dev/null 2>&1
}

# Public: fail-fast dependency check with an actionable diagnostic.
dsh::core::require_cmd() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_core_help require_cmd
    return $?
  fi
  local cmd
  for cmd in "$@"; do
    if ! dsh::core::have_cmd "$cmd"; then
      dsh::core::fail "$DSH_RC_USAGE" 'required command not found: %1$s' "$cmd"
      return $?
    fi
  done
  return 0
}

# Public: resolve a logical tool name to an actual command on PATH.
dsh::core::tool() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_core_help tool
    return $?
  fi
  local logical="${1:-}"
  if [[ -z "$logical" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'tool: logical name required'
    return $?
  fi
  local chain="${_dsh_private_core_tools[$logical]:-}"
  if [[ -z "$chain" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'tool: unknown logical name: %1$s' "$logical"
    return $?
  fi

  local upper="${logical^^}"
  local override_name="DARWIN_SH_TOOL_${upper}"
  local override="${!override_name:-}"
  if [[ -n "$override" ]]; then
    if dsh::core::have_cmd "$override"; then
      printf '%s\n' "$override"
      return 0
    fi
    dsh::core::warn_once "tool-override-$logical" \
      '%1$s=%2$s is unavailable; falling back to [%3$s]' \
      "$override_name" "$override" "$chain"
  fi

  # Intentional word splitting: the chain is a fixed, module-owned list of
  # command names, not user input.
  # shellcheck disable=SC2086
  local candidate
  for candidate in $chain; do
    if dsh::core::have_cmd "$candidate"; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  dsh::core::fail "$DSH_RC_TRANSIENT" \
    'tool: no implementation for: %1$s (tried [%2$s])' "$logical" "$chain"
  return $?
}

# Public: emit a warning once per key, so a degraded path is auditable but
# does not flood stderr in a loop. State is process-local: call this in the
# current shell, not inside $(...), which would discard the marker.
dsh::core::warn_once() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_core_help warn_once
    return $?
  fi
  local key="${1:-}"
  if [[ -z "$key" ]]; then
    return 0
  fi
  shift
  if [[ -n "${_dsh_private_core_warned[$key]:-}" ]]; then
    return 0
  fi
  _dsh_private_core_warned[$key]=1
  local rendered
  rendered="$(dsh::i18n::t -n "$@")"
  dsh::i18n::t 'dsh: warn: %1$s' "$rendered" >&2
}

# Public: dry-run probe. State-changing modules consult this before acting.
dsh::core::dry_run() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_core_help dry_run
    return $?
  fi
  case "$DARWIN_SH_DRY_RUN" in
    1|true|TRUE|yes|YES|on|ON) return 0 ;;
    *) return 1 ;;
  esac
}
