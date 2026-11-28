#!/usr/bin/env bash
# Bounded concurrency (process.sh) and structured scheduling (sched.sh).
# Handlers run in subshells; statistics come back through --into, not stdout.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
if [[ -z "${DARWIN_SH_LIB_DIR:-}" ]]; then
  DARWIN_SH_LIB_DIR="$REPO_ROOT/src/darwin_shell/share"
  export DARWIN_SH_LIB_DIR
fi
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use i18n core process sched

export DARWIN_SH_TMPDIR="${DARWIN_SH_TMPDIR:-/tmp}"
WORK_DIR="$(mktemp -d "$DARWIN_SH_TMPDIR/dsh-example-sched.XXXXXX")"
trap 'rm -rf -- "$WORK_DIR"' EXIT

printf 'a\nb\nc\nd\n' > "$WORK_DIR/tasks.txt"
printf 'group-1\ngroup-2\n' > "$WORK_DIR/groups.txt"
printf 'shanghai\nshenzhen\n' > "$WORK_DIR/outers.txt"
printf 'daily\nweekly\n' > "$WORK_DIR/middles.txt"
printf 'item-1\nitem-2\n' > "$WORK_DIR/items.txt"

flat_handler() {
  printf '  flat task %s: %s\n' "$1" "$2"
  [[ "$2" == b ]] && return 5
  [[ "$2" == d ]] && return 1
  return 0
}
group_handler() {
  printf '  group %s\n' "$1"
  return 0
}
group_start() { printf '  [start] %s\n' "$1"; }
group_end() { printf '  [end] %s\n' "$1"; }
nested_handler() {
  printf '  nested %s/%s/%s\n' "$1" "$2" "$3"
  [[ "$3" == item-2 ]] && return 5
  return 0
}
inner_provider() {
  printf 'provided-1\nprovided-2\n'
}
print_stats() {
  local -n _example_stats="$1"
  printf '  total=%s ok=%s skip=%s fail=%s\n' \
    "${_example_stats[total]:-0}" "${_example_stats[ok]:-0}" \
    "${_example_stats[skip]:-0}" "${_example_stats[fail]:-0}"
}

printf '=== 1. process::parallel (flat, bounded) ===\n'
declare -A FLAT_STATS=()
if ! dsh::process::parallel \
  --tasks "$WORK_DIR/tasks.txt" \
  --handler flat_handler \
  --max-parallel 2 \
  --skip-codes 5 \
  --max-failures 3 \
  --into FLAT_STATS; then
  printf '  parallel returned 1 because at least one task failed\n'
fi
print_stats FLAT_STATS

printf '\n=== 2. sched::run --mode flat delegates to process::parallel ===\n'
declare -A SCHED_FLAT=()
if ! dsh::sched::run \
  --mode flat --items "$WORK_DIR/tasks.txt" \
  --handler flat_handler --skip-codes 5 --into SCHED_FLAT; then
  printf '  sched flat returned 1 because at least one task failed\n'
fi
print_stats SCHED_FLAT

printf '\n=== 3. sched::run --mode grouped with hooks ===\n'
declare -A GROUPED=()
dsh::sched::run \
  --mode grouped --groups "$WORK_DIR/groups.txt" \
  --handler group_handler --max-parallel 2 \
  --on-group-start group_start --on-group-end group_end \
  --into GROUPED
print_stats GROUPED

printf '\n=== 4. sched::run --mode nested with limits ===\n'
declare -A NESTED=()
if ! dsh::sched::run \
  --mode nested \
  --outers "$WORK_DIR/outers.txt" --middles "$WORK_DIR/middles.txt" \
  --inner-provider inner_provider --handler nested_handler \
  --skip-codes 5 --limit-outer 2 --limit-middle 1 --limit-inner 2 \
  --into NESTED; then
  printf '  sched nested returned 1 because at least one task failed\n'
fi
print_stats NESTED

printf '\n=== 5. timeout and process lifecycle ===\n'
if dsh::process::run_timeout 1 -- bash -c 'printf "  timeout command finished\n"'; then
  printf '  run_timeout rc=0\n'
fi

PID=''
dsh::process::spawn --pid-into PID -- bash -c 'sleep 2'
printf '  spawned pid=%s alive=%s\n' \
  "$PID" "$(dsh::process::alive "$PID" && printf yes || printf no)"
dsh::process::stop "$PID" --grace 0 --kill-after 1
printf '  stop rc=0, alive=%s\n' \
  "$(dsh::process::alive "$PID" && printf yes || printf no)"

printf '\nOK: scheduling completed\n'
