#!/usr/bin/env bash
# darwin-shell i18n: English msgids with a runtime lookup table. Missing
# translations fall back to the msgid itself, so a language gap never prints
# an empty string or a raw key. This is the lowest layer and depends on no
# other module; it writes its own usage errors directly to stderr.

if [[ -n "${_dsh_private_i18n_sourced:-}" ]]; then
  return 0
fi
_dsh_private_i18n_sourced=1
readonly _dsh_private_i18n_sourced

declare -gA _dsh_private_i18n_table=()
_dsh_private_i18n_lang='en'

_dsh_private_i18n_help() {
  case "${1:-}" in
    t)
      printf '%s\n' \
        'Usage: dsh::i18n::t [-n] <msgid> [args...]' \
        '' \
        'Render <msgid>, using positional placeholders such as %1$s when args' \
        'are supplied. Missing translations fall back to the English msgid.' \
        'With -n, omit the trailing newline.'
      ;;
    set_lang)
      printf '%s\n' \
        'Usage: dsh::i18n::set_lang <zh|en|auto>' \
        '' \
        'Switch the active language and reload its table. "auto" resolves' \
        'from LC_ALL / LC_MESSAGES / LANG, defaulting to English.'
      ;;
    lang)
      printf '%s\n' \
        'Usage: dsh::i18n::lang' \
        '' \
        'Print the resolved language code: zh or en.'
      ;;
    *)
      printf 'dsh::i18n: no help for %s\n' "${1:-<empty>}" >&2
      return 2
      ;;
  esac
}

_dsh_private_i18n_dir() {
  local dir="${DARWIN_SH_LIB_DIR:-}"
  if [[ -z "$dir" ]]; then
    local src="${BASH_SOURCE[0]}"
    dir="$(cd -- "$(dirname -- "$src")" >/dev/null 2>&1 && pwd -P)" || dir=''
  fi
  printf '%s\n' "$dir"
}

_dsh_private_i18n_resolve() {
  local explicit="${DARWIN_SH_LANG:-auto}"
  case "$explicit" in
    zh|zh_*|zh-*) printf 'zh\n'; return 0 ;;
    en|en_*|en-*) printf 'en\n'; return 0 ;;
    auto|'') ;;
    *) printf 'dsh::i18n: unknown DARWIN_SH_LANG=%s; using auto\n' "$explicit" >&2 ;;
  esac
  local loc="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
  case "$loc" in
    zh|zh_*|zh-*) printf 'zh\n' ;;
    *) printf 'en\n' ;;
  esac
}

_dsh_private_i18n_load_table() {
  _dsh_private_i18n_table=()
  if [[ "$_dsh_private_i18n_lang" != "zh" ]]; then
    return 0
  fi
  local dir path
  dir="$(_dsh_private_i18n_dir)" || return $?
  path="$dir/locale/zh_CN.sh"
  if [[ ! -r "$path" ]]; then
    printf 'dsh::i18n: locale table missing: %s; falling back to English\n' "$path" >&2
    return 0
  fi
  source "$path" || return $?
  return 0
}

# Render %1$s, %2$s, ... by scanning, not printf: bash's builtin printf has
# no positional specifiers, and an external printf would add a dependency.
# A literal % that is not followed by <digits>$s is preserved verbatim.
# Global flag: when 1, the caller wants no trailing newline.
_dsh_private_i18n_no_newline=0

_dsh_private_i18n_render() {
  local template="$1" out='' ch next idx j i=0
  shift
  while (( i < ${#template} )); do
    ch="${template:i:1}"
    if [[ "$ch" == '%' ]] && (( i + 3 < ${#template} )); then
      next="${template:i+1:1}"
      if [[ "$next" =~ ^[0-9]$ ]]; then
        idx="$next"
        j=$((i + 2))
        while [[ "${template:j:1}" =~ ^[0-9]$ ]]; do
          idx+="${template:j:1}"
          ((++j))
        done
        if [[ "${template:j:1}" == '$' && "${template:j+1:1}" == 's' ]] \
          && (( idx >= 1 && idx <= $# )); then
          out+="${!idx}"
          i=$((j + 2))
          continue
        fi
      fi
    fi
    out+="$ch"
    ((++i))
  done
  if (( _dsh_private_i18n_no_newline == 1 )); then
    printf '%s' "$out"
  else
    printf '%s\n' "$out"
  fi
}

# Public: render a msgid with optional positional arguments. A literal % in
# the msgid is safe when no args are supplied. -n omits the trailing newline.
dsh::i18n::t() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_i18n_help t
    return $?
  fi
  local no_newline=0
  if [[ "${1:-}" == "-n" ]]; then
    no_newline=1
    shift
  fi
  if (( $# == 0 )); then
    printf 'dsh::i18n::t: msgid required\n' >&2
    return 2
  fi
  local msgid="$1" template
  shift
  template="${_dsh_private_i18n_table[$msgid]-$msgid}"
  _dsh_private_i18n_no_newline=$no_newline
  _dsh_private_i18n_render "$template" "$@"
  local rc=$?
  _dsh_private_i18n_no_newline=0
  return $rc
}

# Public: switch language at runtime. Unknown values are usage errors.
dsh::i18n::set_lang() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_i18n_help set_lang
    return $?
  fi
  local requested="${1:-}"
  case "$requested" in
    zh|zh_*|zh-*) _dsh_private_i18n_lang='zh' ;;
    en|en_*|en-*) _dsh_private_i18n_lang='en' ;;
    auto|'') _dsh_private_i18n_lang="$(_dsh_private_i18n_resolve)" ;;
    *)
      printf 'dsh::i18n::set_lang: invalid language: %s\n' "$requested" >&2
      return 2
      ;;
  esac
  _dsh_private_i18n_load_table
  return $?
}

# Public: print the active language code.
dsh::i18n::lang() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_i18n_help lang
    return $?
  fi
  printf '%s\n' "$_dsh_private_i18n_lang"
  return 0
}

_dsh_private_i18n_lang="$(_dsh_private_i18n_resolve)"
_dsh_private_i18n_load_table
