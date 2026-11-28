#!/usr/bin/env bash
# Four-state checkpoints and generic statistics with cross-process NUL records.
# retry_count is business data: the caller stores it in --json, the library
# never computes or interprets it.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
if [[ -z "${DARWIN_SH_LIB_DIR:-}" ]]; then
  DARWIN_SH_LIB_DIR="$REPO_ROOT/src/darwin_shell/share"
  export DARWIN_SH_LIB_DIR
fi
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use i18n core file checkpoint stats

export DARWIN_SH_TMPDIR="${DARWIN_SH_TMPDIR:-/tmp}"
WORK_DIR="$(mktemp -d "$DARWIN_SH_TMPDIR/dsh-example-checkpoint.XXXXXX")"
trap 'rm -rf -- "$WORK_DIR"' EXIT
mkdir -p "$WORK_DIR/stats"

printf '=== 1. checkpoint layout and four states ===\n'
dsh::checkpoint::configure \
  --root "$WORK_DIR/done" \
  --layout '<stage>/<source>/<type>/<date>/<file>.json'
UNIT="$(dsh::checkpoint::path \
  stage=fetch source=stock type=daily date=20261128 file=ABC)"
printf 'unit path: %s\n' "${UNIT#$WORK_DIR/}"
printf 'initial state: %s\n' "$(dsh::checkpoint::state "$UNIT")"

dsh::checkpoint::mark "$UNIT" done --json '{"status":"ok"}'
printf 'after mark done: state=%s json=%s\n' \
  "$(dsh::checkpoint::state "$UNIT")" "$(dsh::checkpoint::read "$UNIT")"

dsh::checkpoint::mark "$UNIT" fail --json '{"retry_count":1,"error":"timeout"}'
printf 'after mark fail: state=%s json=%s\n' \
  "$(dsh::checkpoint::state "$UNIT")" "$(dsh::checkpoint::read "$UNIT")"
printf 'files now: %s\n' "$(ls "$(dirname "$UNIT")" | tr '\n' ' ')"

dsh::checkpoint::mark "$UNIT" empty
printf 'after mark empty: state=%s\n' "$(dsh::checkpoint::state "$UNIT")"
dsh::checkpoint::clear "$UNIT"
printf 'after clear: state=%s\n' "$(dsh::checkpoint::state "$UNIT")"

printf '\n=== 2. generic counters, lists and messages ===\n'
dsh::stats::init --dims 'success,fail,skipped'
dsh::stats::record success 2
dsh::stats::record fail 1
dsh::stats::add success 3
dsh::stats::list failed 'task with spaces' $'line1\nline2'
dsh::stats::message error 'boom \ path'
printf 'success=%s fail=%s skipped=%s\n' \
  "$(dsh::stats::get success)" "$(dsh::stats::get fail)" "$(dsh::stats::get skipped)"

declare -A RESULT=()
dsh::stats::result --into RESULT
printf 'result keys (sample): %s\n' \
  "$(printf '%s\n' "${!RESULT[@]}" | sort | head -6 | tr '\n' ' ')"

printf '\n=== 3. cross-process flush and merge ===\n'
dsh::stats::flush "$WORK_DIR/stats"
printf 'spool files: %s\n' "$(ls "$WORK_DIR/stats" | tr '\n' ' ')"
dsh::stats::init --dims 'success,fail,skipped'
dsh::stats::merge "$WORK_DIR/stats"
RESULT=()
dsh::stats::result --into RESULT
printf 'after merge success=%s fail=%s list.count=%s\n' \
  "$(dsh::stats::get success)" "$(dsh::stats::get fail)" \
  "${RESULT[list.failed.count]:-0}"

printf '\n=== 4. JSON export with a deterministic jq stub ===\n'
_jq_stub() {
  case "$1" in
    -Rs) printf '["stub-item"]\n' ;;
    -n) printf '{"stub":true}\n' ;;
    *) return 1 ;;
  esac
}
export DARWIN_SH_TOOL_JQ=_jq_stub
dsh::stats::dump_json "$WORK_DIR/stats/report.json" \
  --started 100 --finished 160 --exit-code 0 --stage example
printf 'report written: %s\n' "$(cat "$WORK_DIR/stats/report.json")"

printf '\nOK: checkpoint and stats completed\n'
