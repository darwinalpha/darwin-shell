#!/usr/bin/env bash
# Calendar validation/arithmetic and inode-based locking. The flock stub keeps
# the example runnable on hosts without flock; no real mutual exclusion is used.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
if [[ -z "${DARWIN_SH_LIB_DIR:-}" ]]; then
  DARWIN_SH_LIB_DIR="$REPO_ROOT/src/darwin_shell/share"
  export DARWIN_SH_LIB_DIR
fi
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use i18n core datetime lock

export DARWIN_SH_TMPDIR="${DARWIN_SH_TMPDIR:-/tmp}"
WORK_DIR="$(mktemp -d "$DARWIN_SH_TMPDIR/dsh-example-lock.XXXXXX")"
LOCK_DIR="$WORK_DIR/locks"
trap 'rm -rf -- "$WORK_DIR"' EXIT
mkdir -p "$LOCK_DIR"

printf '=== 1. frozen clock ===\n'
export DARWIN_SH_NOW=1764288000
printf 'now=%s\n' "$(dsh::datetime::now)"
printf 'stamp=%s\n' "$(dsh::datetime::stamp)"
printf 'today=%s compact=%s\n' \
  "$(dsh::datetime::today)" "$(dsh::datetime::today compact)"
unset DARWIN_SH_NOW

printf '\n=== 2. format conversion and real calendar validation ===\n'
printf 'to_compact=%s\n' "$(dsh::datetime::to_compact 2026-11-28)"
printf 'to_standard=%s\n' "$(dsh::datetime::to_standard 20261128)"
printf 'normalize=%s\n' "$(dsh::datetime::normalize 20261128)"
if dsh::datetime::valid 20260230; then
  printf 'unexpected: 2026-02-30 accepted\n' >&2
  exit 10
fi
printf '2026-02-30 rejected; compare=%s\n' \
  "$(dsh::datetime::compare 2026-01-01 20260102)"

printf '\n=== 3. date arithmetic and month range (GNU/BSD hidden) ===\n'
printf '2026-02-28 +1 day = %s\n' "$(dsh::datetime::add 2026-02-28 '+1 day')"
printf '2026-03-31 -1 month = %s\n' "$(dsh::datetime::add 2026-03-31 '-1 month')"
printf '2026-02 range = %s\n' "$(dsh::datetime::month_range 2026-02 | tr '\n' ' ')"

printf '\n=== 4. lock stub records argv ===\n'
LOCK_LOG="$WORK_DIR/flock-argv.log"
_flock_stub() {
  printf '%q ' "$@" >> "$LOCK_LOG"
  printf '\n' >> "$LOCK_LOG"
  return 0
}
export DARWIN_SH_TOOL_FLOCK=_flock_stub

FD=''
dsh::lock::acquire job-a --dir "$LOCK_DIR" --into FD
printf 'acquired fd=%s\n' "$FD"
dsh::lock::release "$FD"
printf 'released fd=%s\n' "$FD"

printf '\n=== 5. with_lock wraps the critical section ===\n'
dsh::lock::with_lock job-b --dir "$LOCK_DIR" -- printf 'critical section executed\n'
printf 'with_lock rc=0\n'

printf '\n=== 6. stale lock dry run ===\n'
printf 'placeholder\n' > "$LOCK_DIR/old.lock"
touch -t 202601010000 "$LOCK_DIR/old.lock"
dsh::lock::prune_stale 1 --dir "$LOCK_DIR" --dry-run
printf 'recorded flock argv:\n'
cat "$LOCK_LOG"

printf '\nOK: datetime and lock completed\n'
