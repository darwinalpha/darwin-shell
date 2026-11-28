#!/usr/bin/env bash
# File primitives and JSON helpers. jq is injected as a deterministic stub so
# the example runs on hosts without jq while still showing the argv contract.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
if [[ -z "${DARWIN_SH_LIB_DIR:-}" ]]; then
  DARWIN_SH_LIB_DIR="$REPO_ROOT/src/darwin_shell/share"
  export DARWIN_SH_LIB_DIR
fi
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use i18n core file json

export DARWIN_SH_TMPDIR="${DARWIN_SH_TMPDIR:-/tmp}"
WORK_DIR="$(mktemp -d "$DARWIN_SH_TMPDIR/dsh-example-files.XXXXXX")"
EXTRA_DIR="$(dsh::file::temp_dir example)"
trap 'rm -rf -- "$WORK_DIR" "$EXTRA_DIR"' EXIT
mkdir -p "$WORK_DIR/data/empty" "$WORK_DIR/locks"

printf '=== 1. file inspection ===\n'
printf 'alpha\nbeta\n' > "$WORK_DIR/data/sample.txt"
printf 'size(sample.txt)=%s bytes\n' "$(dsh::file::size "$WORK_DIR/data/sample.txt")"
printf 'count(data/*.txt)=%s\n' "$(dsh::file::count "$WORK_DIR/data" '*.txt')"
printf 'is_empty(data/empty)=%s\n' \
  "$(dsh::file::is_empty "$WORK_DIR/data/empty" && printf yes || printf no)"
if ! dsh::file::size "$WORK_DIR/data/missing.txt" >/dev/null 2>&1; then
  printf 'missing file returns a non-zero code instead of printing N/A\n'
fi

printf '\n=== 2. atomic write from stdin ===\n'
printf '{"name":"example"}\n' | dsh::file::atomic_write "$WORK_DIR/data/payload.json"
cat "$WORK_DIR/data/payload.json"
printf 'temp dir prefix: %s\n' "$(basename "$EXTRA_DIR")"

printf '\n=== 3. stale-file dry run ===\n'
printf 'old\n' > "$WORK_DIR/locks/stale.lock"
touch -t 202601010000 "$WORK_DIR/locks/stale.lock"
dsh::file::prune_stale "$WORK_DIR/locks" 1 --name '*.lock' --dry-run
printf 'stale file still exists after --dry-run: %s\n' \
  "$([[ -f "$WORK_DIR/locks/stale.lock" ]] && printf yes || printf no)"

printf '\n=== 4. jq stub: record argv, return deterministic output ===\n'
JQ_LOG="$WORK_DIR/jq-argv.log"
_jq_stub() {
  printf '%q ' "$@" >> "$JQ_LOG"
  printf '\n' >> "$JQ_LOG"
  case "$1" in
    empty) return 0 ;;
    -r) printf 'stub-value\n' ;;
    *) printf '{"stub":true}\n' ;;
  esac
}
export DARWIN_SH_TOOL_JQ=_jq_stub

printf 'json::exists=%s\n' \
  "$(dsh::json::exists "$WORK_DIR/data/payload.json" && printf yes || printf no)"
dsh::json::valid "$WORK_DIR/data/payload.json"
printf 'json::valid=ok\n'
printf 'json::get(.name)=%s\n' \
  "$(dsh::json::get "$WORK_DIR/data/payload.json" '.name' --default fallback)"
printf 'json::get_raw(.n)=%s\n' \
  "$(dsh::json::get_raw "$WORK_DIR/data/payload.json" '.n')"

printf '\n=== 5. atomic JSON update with --arg (no string interpolation) ===\n'
dsh::json::set "$WORK_DIR/data/payload.json" '. + {note:$note}' \
  --arg 'note=value with spaces'
printf 'recorded jq argv:\n'
cat "$JQ_LOG"
printf 'file after set:\n'
cat "$WORK_DIR/data/payload.json"

printf '\nOK: files and json completed\n'
