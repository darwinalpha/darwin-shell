#!/usr/bin/env bash
# darwin-shell datetime: date formatting, calendar validation and arithmetic.
# Pure-bash work stays in bash; GNU/BSD date differences are isolated in one
# style probe. TZ is applied per invocation only, never exported globally.

# Dependencies sit below this module. Load them before the guard so a failed
# dependency is retryable on the next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_datetime_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_datetime_self%/*}/i18n.sh" || return $?
    unset _dsh_private_datetime_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_datetime_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_datetime_self%/*}/core.sh" || return $?
    unset _dsh_private_datetime_self
  fi
fi

if [[ -n "${_dsh_private_datetime_sourced:-}" ]]; then
  return 0
fi
_dsh_private_datetime_sourced=1
readonly _dsh_private_datetime_sourced

_dsh_private_datetime_help() {
  case "${1:-}" in
    now)
      dsh::i18n::t 'Usage: dsh::datetime::now'
      printf '\n'
      dsh::i18n::t 'Print the current epoch seconds; DARWIN_SH_NOW overrides the clock.'
      ;;
    today)
      dsh::i18n::t 'Usage: dsh::datetime::today [compact|standard]'
      printf '\n'
      dsh::i18n::t 'Print today as YYYY-MM-DD, or compact YYYYMMDD.'
      ;;
    stamp)
      dsh::i18n::t 'Usage: dsh::datetime::stamp'
      printf '\n'
      dsh::i18n::t 'Print the current local time as YYYY-MM-DD HH:MM:SS.'
      ;;
    to_compact|to_standard|normalize)
      dsh::i18n::t 'Usage: dsh::datetime::%1$s <date>' "$1"
      printf '\n'
      case "$1" in
        to_compact) dsh::i18n::t 'Convert YYYY-MM-DD to YYYYMMDD; already-compact input passes through.' ;;
        to_standard) dsh::i18n::t 'Convert YYYYMMDD to YYYY-MM-DD; already-standard input passes through.' ;;
        normalize) dsh::i18n::t 'Normalize a date to YYYY-MM-DD; reject malformed input with code 2.' ;;
      esac
      ;;
    valid)
      dsh::i18n::t 'Usage: dsh::datetime::valid <date>'
      printf '\n'
      dsh::i18n::t 'Return 0 when <date> is a real calendar date, 1 otherwise.'
      ;;
    compare)
      dsh::i18n::t 'Usage: dsh::datetime::compare <a> <b>'
      printf '\n'
      dsh::i18n::t 'Print -1, 0 or 1 after normalizing both dates.'
      ;;
    add)
      dsh::i18n::t 'Usage: dsh::datetime::add <date> <+N unit|-N unit>'
      printf '\n'
      dsh::i18n::t 'Add or subtract days, weeks, months or years; print YYYY-MM-DD.'
      ;;
    month_range)
      dsh::i18n::t 'Usage: dsh::datetime::month_range <YYYY-MM>'
      printf '\n'
      dsh::i18n::t 'Print the first and last day of a month as two YYYY-MM-DD lines.'
      ;;
    *)
      dsh::i18n::t 'dsh::datetime: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

# Every date invocation goes through here so DARWIN_SH_TZ is scoped to the
# child process and never changes the caller's environment.
_dsh_private_datetime_run_date() {
  local date_bin="$1"
  shift
  if [[ -n "${DARWIN_SH_TZ:-}" ]]; then
    TZ="$DARWIN_SH_TZ" "$date_bin" "$@"
  else
    "$date_bin" "$@"
  fi
}

_dsh_private_datetime_is_gnu() {
  local date_bin="$1"
  _dsh_private_datetime_run_date "$date_bin" -d '@0' +%s >/dev/null 2>&1
}

# Public: print epoch seconds, or DARWIN_SH_NOW when it is a valid integer.
dsh::datetime::now() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help now
    return $?
  fi
  if (( $# != 0 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: too many arguments' now
    return $?
  fi
  if [[ -n "${DARWIN_SH_NOW:-}" ]]; then
    if [[ ! "$DARWIN_SH_NOW" =~ ^[0-9]+$ ]]; then
      dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::now: invalid DARWIN_SH_NOW: %1$s' "$DARWIN_SH_NOW"
      return $?
    fi
    printf '%s\n' "$DARWIN_SH_NOW"
    return 0
  fi
  local date_bin
  date_bin="$(dsh::core::tool date)" || return $?
  _dsh_private_datetime_run_date "$date_bin" +%s
}

_dsh_private_datetime_epoch_ymd() {
  local epoch="$1" date_bin
  date_bin="$(dsh::core::tool date)" || return $?
  if _dsh_private_datetime_is_gnu "$date_bin"; then
    _dsh_private_datetime_run_date "$date_bin" -d "@$epoch" +%Y-%m-%d
  else
    _dsh_private_datetime_run_date "$date_bin" -j -f '%s' "$epoch" +%Y-%m-%d
  fi
}

# Public: print today's date in the requested format.
dsh::datetime::today() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help today
    return $?
  fi
  if (( $# > 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: too many arguments' today
    return $?
  fi
  local style="${1:-standard}" epoch ymd
  case "$style" in
    standard|compact) ;;
    *)
      dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::today: invalid format: %1$s' "$style"
      return $?
      ;;
  esac
  epoch="$(dsh::datetime::now)" || return $?
  ymd="$(_dsh_private_datetime_epoch_ymd "$epoch")" || return $?
  if [[ "$style" == compact ]]; then
    dsh::datetime::to_compact "$ymd"
  else
    printf '%s\n' "$ymd"
  fi
}

# Public: print a local timestamp with second precision.
dsh::datetime::stamp() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help stamp
    return $?
  fi
  if (( $# != 0 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: too many arguments' stamp
    return $?
  fi
  local epoch date_bin
  epoch="$(dsh::datetime::now)" || return $?
  date_bin="$(dsh::core::tool date)" || return $?
  if _dsh_private_datetime_is_gnu "$date_bin"; then
    _dsh_private_datetime_run_date "$date_bin" -d "@$epoch" '+%Y-%m-%d %H:%M:%S'
  else
    _dsh_private_datetime_run_date "$date_bin" -j -f '%s' "$epoch" '+%Y-%m-%d %H:%M:%S'
  fi
}

# Public: convert a standard date to compact form.
dsh::datetime::to_compact() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help to_compact
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: missing argument' to_compact
    return $?
  fi
  if [[ "$1" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}${BASH_REMATCH[2]}${BASH_REMATCH[3]}"
  elif [[ "$1" =~ ^[0-9]{8}$ ]]; then
    printf '%s\n' "$1"
  else
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::to_compact: invalid date: %1$s' "$1"
    return $?
  fi
}

# Public: convert a compact date to standard form.
dsh::datetime::to_standard() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help to_standard
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: missing argument' to_standard
    return $?
  fi
  if [[ "$1" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]]; then
    printf '%s\n' "$1"
  elif [[ "$1" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})$ ]]; then
    printf '%s-%s-%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
  else
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::to_standard: invalid date: %1$s' "$1"
    return $?
  fi
}

# Public: normalize either accepted form to YYYY-MM-DD.
dsh::datetime::normalize() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help normalize
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: missing argument' normalize
    return $?
  fi
  local out
  out="$(dsh::datetime::to_standard "$1")" || {
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::normalize: invalid date: %1$s' "$1"
    return $?
  }
  printf '%s\n' "$out"
}

# Public: validate a real calendar date, independent of locale and date flags.
dsh::datetime::valid() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help valid
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: missing argument' valid
    return $?
  fi
  local value="$1" y m d max
  if [[ "$value" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]]; then
    y="${BASH_REMATCH[1]}"
    m="${BASH_REMATCH[2]}"
    d="${BASH_REMATCH[3]}"
  elif [[ "$value" =~ ^[0-9]{8}$ ]]; then
    y="${value:0:4}"
    m="${value:4:2}"
    d="${value:6:2}"
  else
    return 1
  fi
  y=$((10#$y))
  m=$((10#$m))
  d=$((10#$d))
  (( y >= 1 && m >= 1 && m <= 12 )) || return 1
  case "$m" in
    1|3|5|7|8|10|12) max=31 ;;
    4|6|9|11) max=30 ;;
    2)
      if (( (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 )); then
        max=29
      else
        max=28
      fi
      ;;
  esac
  (( d >= 1 && d <= max ))
}

# Public: compare two dates after normalization. Output -1, 0 or 1.
dsh::datetime::compare() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help compare
    return $?
  fi
  if (( $# != 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: expected <a> <b>' compare
    return $?
  fi
  local a b
  a="$(dsh::datetime::normalize "$1")" || return $?
  b="$(dsh::datetime::normalize "$2")" || return $?
  local LC_ALL=C
  if [[ "$a" < "$b" ]]; then
    printf -- '-1\n'
  elif [[ "$a" > "$b" ]]; then
    printf '1\n'
  else
    printf '0\n'
  fi
}

# Public: add a signed amount of days/weeks/months/years to a date.
dsh::datetime::add() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help add
    return $?
  fi
  if (( $# != 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: expected <date> <expr>' add
    return $?
  fi
  local date="$1" expr="$2" ymd sign amount unit letter date_bin
  ymd="$(dsh::datetime::normalize "$date")" || return $?
  if [[ ! "$expr" =~ ^([+-])([0-9]+)[[:space:]]+(day|days|week|weeks|month|months|year|years)$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::add: invalid expression: %1$s' "$expr"
    return $?
  fi
  sign="${BASH_REMATCH[1]}"
  amount="${BASH_REMATCH[2]}"
  unit="${BASH_REMATCH[3]}"
  case "$unit" in
    day|days) letter=d ;;
    week|weeks) letter=w ;;
    month|months) letter=m ;;
    year|years) letter=y ;;
  esac
  date_bin="$(dsh::core::tool date)" || return $?
  if _dsh_private_datetime_is_gnu "$date_bin"; then
    _dsh_private_datetime_run_date "$date_bin" -d "$ymd $sign$amount $unit" +%Y-%m-%d
  else
    _dsh_private_datetime_run_date "$date_bin" -j -v"${sign}${amount}${letter}" -f '%Y-%m-%d' "$ymd" +%Y-%m-%d
  fi
}

# Public: print the first and last day of a month as two YYYY-MM-DD lines.
dsh::datetime::month_range() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_datetime_help month_range
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::%1$s: missing argument' month_range
    return $?
  fi
  local month="$1" year mon start end date_bin
  if [[ ! "$month" =~ ^([0-9]{4})-([0-9]{2})$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::month_range: invalid month: %1$s' "$month"
    return $?
  fi
  year="${BASH_REMATCH[1]}"
  mon="${BASH_REMATCH[2]}"
  mon=$((10#$mon))
  if (( mon < 1 || mon > 12 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::datetime::month_range: invalid month: %1$s' "$month"
    return $?
  fi
  start="${year}-$(printf '%02d' "$mon")-01"
  date_bin="$(dsh::core::tool date)" || return $?
  if _dsh_private_datetime_is_gnu "$date_bin"; then
    end="$(_dsh_private_datetime_run_date "$date_bin" -d "$start +1 month -1 day" +%Y-%m-%d)" || return $?
  else
    end="$(_dsh_private_datetime_run_date "$date_bin" -j -v+1m -v-1d -f '%Y-%m-%d' "$start" +%Y-%m-%d)" || return $?
  fi
  printf '%s\n%s\n' "$start" "$end"
}
