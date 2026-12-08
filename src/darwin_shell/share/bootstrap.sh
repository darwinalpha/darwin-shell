#!/usr/bin/env bash
# darwin-shell bootstrap: the only shell file a consumer sources directly.
# Contract: sourced only; sets no shell options, installs no trap, writes no
# stdout on success. Requires bash >= 4.3 (associative arrays and namerefs).

# Module-specific guard. An if-block keeps this safe under caller's set -e.
if [[ -n "${_dsh_private_bootstrap_sourced:-}" ]]; then
  return 0
fi
_dsh_private_bootstrap_sourced=1
readonly _dsh_private_bootstrap_sourced

DARWIN_SH_VERSION="${DARWIN_SH_VERSION:-0.2.0}"
declare -gA _dsh_private_bootstrap_loaded=()
_dsh_private_bootstrap_self="${BASH_SOURCE[0]}"
_dsh_private_bootstrap_dir=''

_dsh_private_bootstrap_resolve_dir() {
  local dir="${DARWIN_SH_LIB_DIR:-}"
  if [[ -z "$dir" ]]; then
    local src_dir
    src_dir="$(cd -- "$(dirname -- "$_dsh_private_bootstrap_self")" >/dev/null 2>&1 && pwd -P)" || src_dir=''
    dir="$src_dir"
  fi
  if [[ -z "$dir" ]] || [[ ! -d "$dir" ]]; then
    printf 'dsh: cannot locate library directory; set DARWIN_SH_LIB_DIR\n' >&2
    return 1
  fi
  printf '%s\n' "$dir"
}

_dsh_private_bootstrap_ensure_dir() {
  if [[ -z "$_dsh_private_bootstrap_dir" ]]; then
    _dsh_private_bootstrap_dir="$(_dsh_private_bootstrap_resolve_dir)" || return $?
  fi
}

# Public: print the resolved library directory (stdout is data here).
dsh::lib_dir() {
  _dsh_private_bootstrap_ensure_dir || return $?
  printf '%s\n' "$_dsh_private_bootstrap_dir"
}

# Public: load named modules, at most once each, in argument order.
# Unknown or unreadable modules are usage errors (exit code 2).
dsh::use() {
  local module path
  if (( $# == 0 )); then
    return 0
  fi
  _dsh_private_bootstrap_ensure_dir || return $?
  for module in "$@"; do
    case "$module" in
      i18n|core|env|terminal|log|cli|file|json|datetime|lock|process|sched|checkpoint|stats|notify|queue|worker) ;;
      *)
        printf 'dsh: unknown module: %s\n' "$module" >&2
        return 2
        ;;
    esac
    if [[ -n "${_dsh_private_bootstrap_loaded[$module]:-}" ]]; then
      continue
    fi
    path="${_dsh_private_bootstrap_dir}/${module}.sh"
    if [[ ! -r "$path" ]]; then
      printf 'dsh: cannot read module: %s\n' "$path" >&2
      return 2
    fi
    if ! source "$path"; then
      printf 'dsh: failed to load module: %s\n' "$module" >&2
      return 1
    fi
    _dsh_private_bootstrap_loaded[$module]=1
  done
}
