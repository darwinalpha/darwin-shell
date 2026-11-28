#!/usr/bin/env bash
# darwin-shell file: filesystem mechanics shared by scripts.
# Public functions print only the documented data (size, count, path, prune
# result) and return a status. No function exits, installs a trap or changes
# the caller's shell options. Temporary state lives next to the target so a
# rename stays on the same filesystem.

# Dependencies sit below this module. Load them before the guard so a failed
# dependency is retryable on the next source attempt.
if ! declare -F dsh::i18n::t >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use i18n || return $?
  else
    _dsh_private_file_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_file_self%/*}/i18n.sh" || return $?
    unset _dsh_private_file_self
  fi
fi
if ! declare -F dsh::core::fail >/dev/null 2>&1; then
  if declare -F dsh::use >/dev/null 2>&1; then
    dsh::use core || return $?
  else
    _dsh_private_file_self="${BASH_SOURCE[0]}"
    source "${_dsh_private_file_self%/*}/core.sh" || return $?
    unset _dsh_private_file_self
  fi
fi

if [[ -n "${_dsh_private_file_sourced:-}" ]]; then
  return 0
fi
_dsh_private_file_sourced=1
readonly _dsh_private_file_sourced

_dsh_private_file_help() {
  case "${1:-}" in
    size)
      dsh::i18n::t 'Usage: dsh::file::size <file>'
      printf '\n'
      dsh::i18n::t 'Print the size of <file> in bytes. Returns 1 when missing.'
      ;;
    count)
      dsh::i18n::t 'Usage: dsh::file::count <dir> [pattern]'
      printf '\n'
      dsh::i18n::t 'Count files under <dir>, optionally filtered by name pattern.'
      ;;
    is_empty)
      dsh::i18n::t 'Usage: dsh::file::is_empty <dir>'
      printf '\n'
      dsh::i18n::t 'Return 0 when <dir> has no entries, 2 when unreadable.'
      ;;
    atomic_write)
      dsh::i18n::t 'Usage: dsh::file::atomic_write <target>'
      printf '\n'
      dsh::i18n::t 'Write stdin to <target> via a same-directory temp file, then rename.'
      ;;
    temp_dir)
      dsh::i18n::t 'Usage: dsh::file::temp_dir [prefix]'
      printf '\n'
      dsh::i18n::t 'Create a temp directory under DARWIN_SH_TMPDIR and print its path.'
      ;;
    prune_stale)
      dsh::i18n::t 'Usage: dsh::file::prune_stale <dir> <days> [--name PATTERN] [--dry-run]'
      printf '\n'
      dsh::i18n::t 'Delete entries under <dir> older than <days>, optionally by name pattern.'
      ;;
    *)
      dsh::i18n::t 'dsh::file: no help for %1$s' "${1:-<empty>}" >&2
      return "$DSH_RC_USAGE"
      ;;
  esac
}

_dsh_private_file_readable_dir() {
  local dir="$1"
  [[ -d "$dir" && -r "$dir" && -x "$dir" ]]
}

# Public: print the size of <file> in bytes. Missing files are a status, not
# the string "N/A", so callers can branch without parsing output.
dsh::file::size() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_file_help size
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: missing argument' size
    return $?
  fi
  local file="$1"
  if [[ ! -e "$file" ]]; then
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::file::size: not found: %1$s' "$file"
    return $?
  fi

  local out=''
  if dsh::core::have_cmd stat; then
    # GNU and BSD stat disagree on the format flag; try both before falling
    # back to wc, which is the portable but slower byte counter.
    out="$(stat -c %s "$file" 2>/dev/null || true)"
    if [[ ! "$out" =~ ^[0-9]+$ ]]; then
      out="$(stat -f %z "$file" 2>/dev/null || true)"
    fi
  fi
  if [[ ! "$out" =~ ^[0-9]+$ ]] && dsh::core::have_cmd wc; then
    out="$(wc -c < "$file" 2>/dev/null || true)"
    out="${out//[[:space:]]/}"
  fi
  if [[ ! "$out" =~ ^[0-9]+$ ]]; then
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::file::size: cannot stat: %1$s' "$file"
    return $?
  fi
  printf '%s\n' "$out"
}

# Public: count regular files under <dir>, optionally matching a name pattern.
# An unreadable directory is a usage error, never a misleading zero.
dsh::file::count() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_file_help count
    return $?
  fi
  if (( $# < 1 || $# > 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: expected 1 or 2 arguments' count
    return $?
  fi
  local dir="$1" pattern="${2:-}"
  if ! _dsh_private_file_readable_dir "$dir"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: cannot read directory: %2$s' count "$dir"
    return $?
  fi

  local -a find_args=("$dir" -mindepth 1 -type f)
  [[ -n "$pattern" ]] && find_args+=(-name "$pattern")
  local count=0 entry
  # NUL-delimited reads keep unusual file names from being counted twice.
  while IFS= read -r -d '' entry; do
    count=$((count + 1))
  done < <(find "${find_args[@]}" -print0 2>/dev/null)
  printf '%s\n' "$count"
}

# Public: return 0 when <dir> has no entries, 2 when it cannot be read.
# The glob runs in a subshell so dotglob/nullglob never leak to the caller.
dsh::file::is_empty() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_file_help is_empty
    return $?
  fi
  if (( $# != 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: missing argument' is_empty
    return $?
  fi
  local dir="$1"
  if ! _dsh_private_file_readable_dir "$dir"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: cannot read directory: %2$s' is_empty "$dir"
    return $?
  fi
  (
    shopt -s nullglob dotglob
    local -a entries=("$dir"/*)
    (( ${#entries[@]} == 0 ))
  )
}

# Public: atomically replace <target> with stdin. The temp file is created in
# the target's own directory so mv cannot cross a filesystem boundary. On any
# failure the temp file is removed explicitly: installed libraries never set
# a trap on behalf of the calling script.
dsh::file::atomic_write() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_file_help atomic_write
    return $?
  fi
  if (( $# != 1 )) || [[ -z "${1:-}" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: missing argument' atomic_write
    return $?
  fi
  local target="$1" dir base tmp
  base="${target##*/}"
  if [[ -z "$base" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::atomic_write: invalid target: %1$s' "$target"
    return $?
  fi
  dir="${target%/*}"
  [[ "$dir" != "$target" ]] || dir='.'
  if [[ ! -d "$dir" || ! -w "$dir" ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: cannot write directory: %2$s' atomic_write "$dir"
    return $?
  fi

  tmp="$(mktemp "$dir/.${base}.tmp.XXXXXX" 2>/dev/null)" || {
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::file::%1$s: cannot create temp file in: %2$s' atomic_write "$dir"
    return $?
  }
  if ! cat > "$tmp"; then
    rm -f -- "$tmp"
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::file::%1$s: failed to write temp file for: %2$s' atomic_write "$target"
    return $?
  fi
  if ! mv -f -- "$tmp" "$target"; then
    rm -f -- "$tmp"
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::file::%1$s: failed to replace: %2$s' atomic_write "$target"
    return $?
  fi
  return 0
}

# Public: create a temp directory and print its path. DARWIN_SH_TMPDIR wins
# over TMPDIR; the prefix is restricted to a safe filename character set.
dsh::file::temp_dir() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_file_help temp_dir
    return $?
  fi
  if (( $# > 1 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: too many arguments' temp_dir
    return $?
  fi
  local prefix="${1:-darwin-shell}"
  if [[ ! "$prefix" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::temp_dir: invalid prefix: %1$s' "$prefix"
    return $?
  fi
  local root="${DARWIN_SH_TMPDIR:-${TMPDIR:-/tmp}}"
  root="${root%/}"
  [[ -n "$root" ]] || root='/'
  local path
  path="$(mktemp -d "$root/${prefix}.XXXXXX" 2>/dev/null)" || {
    dsh::core::fail "$DSH_RC_FAILURE" 'dsh::file::temp_dir: cannot create under: %1$s' "$root"
    return $?
  }
  printf '%s\n' "$path"
}

# Public: remove entries under <dir> older than <days>. Only mtime and an
# optional name pattern decide; lock ownership belongs to lock.sh. Dry-run
# prints the candidates instead of deleting, honouring DARWIN_SH_DRY_RUN too.
# Normal mode prints the number of removed entries.
dsh::file::prune_stale() {
  if [[ "${1:-}" == "--help" ]]; then
    _dsh_private_file_help prune_stale
    return $?
  fi
  if (( $# < 2 )); then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::prune_stale: expected <dir> <days> [options]'
    return $?
  fi
  local dir="$1" days="$2" pattern='' dry=0
  if [[ ! "$days" =~ ^[0-9]+$ ]]; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::prune_stale: days must be a non-negative integer: %1$s' "$days"
    return $?
  fi
  shift 2
  while (( $# )); do
    case "$1" in
      --name)
        if (( $# < 2 )); then
          dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::prune_stale: --name requires a value'
          return $?
        fi
        pattern="$2"
        shift 2
        ;;
      --dry-run)
        dry=1
        shift
        ;;
      *)
        dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::prune_stale: unknown option: %1$s' "$1"
        return $?
        ;;
    esac
  done
  if ! _dsh_private_file_readable_dir "$dir"; then
    dsh::core::fail "$DSH_RC_USAGE" 'dsh::file::%1$s: cannot read directory: %2$s' prune_stale "$dir"
    return $?
  fi

  local -a find_args=("$dir" -mindepth 1 -mtime "+$days")
  [[ -n "$pattern" ]] && find_args+=(-name "$pattern")
  find_args+=(-print0)
  local -a entries=()
  local entry
  while IFS= read -r -d '' entry; do
    entries+=("$entry")
  done < <(find "${find_args[@]}" 2>/dev/null)

  if (( dry )) || dsh::core::dry_run; then
    for entry in "${entries[@]}"; do
      printf '%s\n' "$entry"
    done
    return 0
  fi

  local removed=0
  for entry in "${entries[@]}"; do
    if rm -rf -- "$entry"; then
      removed=$((removed + 1))
    fi
  done
  printf '%s\n' "$removed"
}
