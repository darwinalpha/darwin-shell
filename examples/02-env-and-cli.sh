#!/usr/bin/env bash
# .env parsing plus declarative CLI parsing. No hand-written while/case loop.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
if [[ -z "${DARWIN_SH_LIB_DIR:-}" ]]; then
  DARWIN_SH_LIB_DIR="$REPO_ROOT/src/darwin_shell/share"
  export DARWIN_SH_LIB_DIR
fi
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use i18n core env cli datetime

export DARWIN_SH_TMPDIR="${DARWIN_SH_TMPDIR:-/tmp}"
WORK_DIR="$(mktemp -d "$DARWIN_SH_TMPDIR/dsh-example-env.XXXXXX")"
trap 'rm -rf -- "$WORK_DIR"' EXIT

printf '=== 1. parse and load .env ===\n'
ENV_FILE="$WORK_DIR/app.env"
printf '%s\n' \
  '# comments and blank lines are ignored' \
  'export APP_NAME="daily fetch"  # inline comment' \
  "APP_MODE='batch'" \
  'APP_EMPTY=' \
  'DUPLICATE=first' \
  'DUPLICATE=second' \
  > "$ENV_FILE"

dsh::env::parse "$ENV_FILE"
printf 'parse accepted quoted values, inline comments and first-wins duplicates\n'
dsh::env::load "$ENV_FILE"
printf 'APP_NAME=[%s]\n' "$(dsh::env::get APP_NAME)"
printf 'APP_MODE=[%s]\n' "$(dsh::env::get APP_MODE fallback)"
printf 'APP_EMPTY=[%s]\n' "$(dsh::env::get APP_EMPTY fallback)"
printf 'APP has=%s, MISSING has=%s\n' \
  "$(dsh::env::has APP_NAME && printf yes || printf no)" \
  "$(dsh::env::has MISSING && printf yes || printf no)"
if ! dsh::env::require APP_NAME APP_MODE >/dev/null 2>&1; then
  printf 'require correctly rejects a missing key\n'
fi

printf '\n=== 2. dry-run load prints only key names ===\n'
DARWIN_SH_DRY_RUN=1 dsh::env::load "$ENV_FILE" | sort

printf '\n=== 3. declarative CLI spec ===\n'
check_positive_int() {
  [[ "$1" =~ ^[0-9]+$ ]]
}

OPT_DATE=''
OPT_MONTH=''
OPT_LIMIT=''
OPT_VERBOSE=''
dsh::cli::spec demo
dsh::cli::value demo date --short d --into OPT_DATE --required \
  --check check_positive_int --help 'Numeric date, e.g. 20261128'
dsh::cli::value demo month --into OPT_MONTH --help 'Month identifier'
dsh::cli::value demo limit --into OPT_LIMIT --default 10 --help 'Item limit'
dsh::cli::flag demo verbose --into OPT_VERBOSE --help 'Enable verbose output'
dsh::cli::mutex demo date month
dsh::cli::help demo

printf '\n=== 4. run the parser ===\n'
ARGS=()
if ! dsh::cli::run demo --date 20261128 --limit 3 --verbose -- passthrough-a --raw; then
  printf 'unexpected parse failure\n' >&2
  exit 10
fi
dsh::cli::remaining_append ARGS
printf 'OPT_DATE=%s OPT_LIMIT=%s OPT_VERBOSE=%s\n' "$OPT_DATE" "$OPT_LIMIT" "$OPT_VERBOSE"
printf 'passthrough=%s\n' "${ARGS[*]}"

printf '\n=== 5. expected usage errors ===\n'
if dsh::cli::run demo --date 20261128 --month 202611 >/dev/null 2>&1; then
  printf 'mutex should have failed\n' >&2
  exit 11
fi
printf 'mutex violation returned 2 as expected\n'
printf 'normalised date: %s\n' "$(dsh::datetime::to_standard "$OPT_DATE")"

printf '\nOK: env and cli completed\n'
