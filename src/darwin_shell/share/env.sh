#!/usr/bin/env bash
# darwin-shell env: deterministic parsing of an explicit .env file.
# No variable expansion, no multiline values, no external commands.

# Depend on core before setting the guard: a failed dependency must be
# retryable on the next source attempt.
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    printf 'dsh::env: core module is required; source bootstrap.sh first\n' >&2
    return 2
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  printf 'dsh::env: core module failed to load\n' >&2
  return 2
fi

if [[ -n "${_dsh_private_env_sourced:-}" ]]; then
  return 0
fi
_dsh_private_env_sourced=1
readonly _dsh_private_env_sourced

declare -gA _dsh_private_env_keys=()
declare -gA _dsh_private_env_values=()
declare -gA _dsh_private_env_denied=(
  [BASH_ENV]=1
  [ENV]=1
  [SHELLOPTS]=1
  [BASHOPTS]=1
  [IFS]=1
  [CDPATH]=1
  [PROMPT_COMMAND]=1
  [LD_PRELOAD]=1
)

# Results of the last value parse. Module-internal and process-local: do not
# call parse or load inside $(...), which would discard the parsed state.
_dsh_private_env_value=''
_dsh_private_env_error=''

_dsh_private_env_help() {
  case "${1:-}" in
    parse)
      dsh::i18n::t 'Usage: dsh::env::parse <file>'
      printf '\n'
      dsh::i18n::t 'Parse KEY=VALUE from <file> into an internal map. No exports.'
      dsh::i18n::t 'First duplicate wins. Key must match [A-Za-z_][A-Za-z0-9_]*.'
      dsh::i18n::t 'No ${VAR} expansion and no multiline values.'
      ;;
    load)
      dsh::i18n::t 'Usage: dsh::env::load <file> [--override]'
      printf '\n'
      dsh::i18n::t 'Parse <file> and export its keys. Existing variables are kept'
      dsh::i18n::t 'unless --override is given. Under dry-run, print key names only.'
      ;;
    get)
      dsh::i18n::t 'Usage: dsh::env::get <key> [default]'
      printf '\n'
      dsh::i18n::t 'Print the value of <key> from the environment, or <default>.'
      ;;
    has)
      dsh::i18n::t 'Usage: dsh::env::has <key>'
      printf '\n'
      dsh::i18n::t 'Return 0 when <key> is set, even if its value is empty.'
      ;;
    require)
      dsh::i18n::t 'Usage: dsh::env::require <key>...'
      printf '\n'
      dsh::i18n::t 'Return 0 when every key is set; otherwise fail with code 2.'
      dsh::i18n::t 'Key names may be reported; values are never printed.'
      ;;
    *)
      dsh::i18n::t 'dsh::env: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

_dsh_private_env_trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Parse the text after '=' into _dsh_private_env_value. Quoted values keep
# inner whitespace; only \" and \\ are unescaped in double quotes. Every
# other backslash is literal because no interpolation is supported.
_dsh_private_env_parse_value() {
  local raw="$1" line_no="$2" i=1 ch next rest tail value='' out='' prev=''
  _dsh_private_env_value=''
  _dsh_private_env_error=''

  raw="${raw#"${raw%%[![:space:]]*}"}"
  [[ -n "$raw" ]] || return 0

  if [[ "${raw:0:1}" == "'" ]]; then
    while (( i < ${#raw} )); do
      ch="${raw:i:1}"
      if [[ "$ch" == "'" ]]; then
        value="${raw:1:i-1}"
        rest="${raw:i+1}"
        tail="${rest#"${rest%%[![:space:]]*}"}"
        if [[ -n "$tail" && "$tail" != \#* ]]; then
          _dsh_private_env_error="$(dsh::i18n::t -n 'line %1$s: unexpected text after quoted value' "$line_no")"
          return "$DSH_RC_USAGE"
        fi
        _dsh_private_env_value="$value"
        return 0
      fi
      ((++i))
    done
    _dsh_private_env_error="$(dsh::i18n::t -n 'line %1$s: unterminated single-quoted value' "$line_no")"
    return "$DSH_RC_USAGE"
  fi

  if [[ "${raw:0:1}" == '"' ]]; then
    while (( i < ${#raw} )); do
      ch="${raw:i:1}"
      if [[ "$ch" == '"' ]]; then
        rest="${raw:i+1}"
        tail="${rest#"${rest%%[![:space:]]*}"}"
        if [[ -n "$tail" && "$tail" != \#* ]]; then
          _dsh_private_env_error="$(dsh::i18n::t -n 'line %1$s: unexpected text after quoted value' "$line_no")"
          return "$DSH_RC_USAGE"
        fi
        _dsh_private_env_value="$value"
        return 0
      fi
      if [[ "$ch" == '\' ]]; then
        if (( i + 1 >= ${#raw} )); then
          _dsh_private_env_error="$(dsh::i18n::t -n 'line %1$s: trailing backslash in quoted value' "$line_no")"
          return "$DSH_RC_USAGE"
        fi
        next="${raw:i+1:1}"
        case "$next" in
          '"') value+='"' ;;
          '\') value+='\' ;;
          *) value+="$ch$next" ;;
        esac
        ((i += 2))
        continue
      fi
      value+="$ch"
      ((++i))
    done
    _dsh_private_env_error="$(dsh::i18n::t -n 'line %1$s: unterminated double-quoted value' "$line_no")"
    return "$DSH_RC_USAGE"
  fi

  # Unquoted values end at a comment introduced by whitespace + '#'.
  i=0
  while (( i < ${#raw} )); do
    ch="${raw:i:1}"
    if [[ "$ch" == '#' && ( -z "$prev" || "$prev" == [[:space:]] ) ]]; then
      break
    fi
    out+="$ch"
    prev="$ch"
    ((++i))
  done
  out="${out%"${out##*[![:space:]]}"}"
  _dsh_private_env_value="$out"
  return 0
}

_dsh_private_env_check_key() {
  local key="$1" location="$2"
  if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" '%1$s: invalid key: %2$s' "$location" "$key"
    return $?
  fi
  if [[ -n "${_dsh_private_env_denied[$key]+set}" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" '%1$s: key is not allowed: %2$s' "$location" "$key"
    return $?
  fi
  return 0
}

# Public: parse an explicit file. The result lives in process-local maps and
# is replaced on every call; no environment variable is changed.
dsh::env::parse() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_env_help parse
    return $?
  fi
  local file="${1:-}"
  if [[ -z "$file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'env::parse: file required'
    return $?
  fi
  if [[ ! -r "$file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'env::parse: cannot read: %1$s' "$file"
    return $?
  fi

  _dsh_private_env_keys=()
  _dsh_private_env_values=()

  local line='' line_no=0 trimmed key raw location
  while IFS= read -r line || [[ -n "$line" ]]; do
    ((++line_no))
    line="${line%$'\r'}"
    if (( line_no == 1 )); then
      line="${line#$'\xEF\xBB\xBF'}"
    fi
    location="$file:$line_no"

    trimmed="$(_dsh_private_env_trim "$line")"
    [[ -z "$trimmed" || "$trimmed" == \#* ]] && continue

    if [[ "$trimmed" == export[[:space:]]* ]]; then
      trimmed="${trimmed#export}"
      trimmed="$(_dsh_private_env_trim "$trimmed")"
    fi
    if [[ "$trimmed" != *=* ]]; then
      dsh::core::fail "$DSH_RC_USAGE" '%1$s: expected KEY=VALUE' "$location"
      return $?
    fi

    key="$(_dsh_private_env_trim "${trimmed%%=*}")"
    _dsh_private_env_check_key "$key" "$location" || return $?

    raw="${trimmed#*=}"
    if ! _dsh_private_env_parse_value "$raw" "$line_no"; then
      dsh::core::fail "$DSH_RC_USAGE" '%1$s: %2$s' "$location" "$_dsh_private_env_error"
      return $?
    fi

    # First duplicate wins, matching the common dotenv precedence rule.
    if [[ -n "${_dsh_private_env_values[$key]+set}" ]]; then
      continue
    fi
    _dsh_private_env_keys[$key]=1
    _dsh_private_env_values[$key]="$_dsh_private_env_value"
  done < "$file"
  return 0
}

# Public: parse and export. Under dry-run only key names are printed.
dsh::env::load() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_env_help load
    return $?
  fi
  local file="${1:-}" override=0 arg key
  if [[ -z "$file" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'env::load: file required'
    return $?
  fi
  shift
  for arg in "$@"; do
    case "$arg" in
      --override) override=1 ;;
      *) dsh::core::fail "$DSH_RC_USAGE" 'env::load: unknown option: %1$s' "$arg"; return $? ;;
    esac
  done

  dsh::env::parse "$file" || return $?
  for key in "${!_dsh_private_env_values[@]}"; do
    if (( override == 0 )) && [[ -n "${!key+x}" ]]; then
      continue
    fi
    if dsh::core::dry_run; then
      printf '%s\n' "$key"
      continue
    fi
    export "$key=${_dsh_private_env_values[$key]}"
  done
  return 0
}

# Public: read a key from the environment without touching any file.
dsh::env::get() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_env_help get
    return $?
  fi
  local key="${1:-}"
  _dsh_private_env_check_key "$key" 'env::get' || return $?
  if [[ -n "${!key+x}" ]]; then
    printf '%s\n' "${!key}"
    return 0
  fi
  printf '%s\n' "${2:-}"
  return 0
}

# Public: distinguish an unset key from an explicitly empty one.
dsh::env::has() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_env_help has
    return $?
  fi
  local key="${1:-}"
  _dsh_private_env_check_key "$key" 'env::has' || return $?
  [[ -n "${!key+x}" ]]
}

# Public: fail fast when required keys are unset. Values are never printed.
dsh::env::require() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_env_help require
    return $?
  fi
  if (( $# == 0 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'env::require: at least one key required'
    return $?
  fi
  local key
  for key in "$@"; do
    _dsh_private_env_check_key "$key" 'env::require' || return $?
    if [[ -z "${!key+x}" ]]; then
      dsh::core::fail "$DSH_RC_USAGE" 'env::require: missing %1$s' "$key"
      return $?
    fi
  done
  return 0
}
