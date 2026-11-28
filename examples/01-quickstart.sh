#!/usr/bin/env bash
# Bootstrap, dependency checks, i18n, logging and explicit failure handling.
# The library never installs traps or changes shell options; this caller does.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
if [[ -z "${DARWIN_SH_LIB_DIR:-}" ]]; then
  DARWIN_SH_LIB_DIR="$REPO_ROOT/src/darwin_shell/share"
  export DARWIN_SH_LIB_DIR
fi
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use i18n core terminal log

printf '=== 1. version and module loading ===\n'
printf 'lib dir: %s\n' "$DARWIN_SH_LIB_DIR"
printf 'dsh::use loaded: i18n core terminal log\n'
printf 'bash option flags: %s (unchanged by sourcing)\n' "$-"
printf 'traps installed by library: %s\n' "$(trap -p | wc -l)"

printf '\n=== 2. dependency checks ===\n'
if dsh::core::have_cmd bash; then
  printf 'have_cmd bash: yes\n'
fi
dsh::core::require_cmd bash
printf 'require_cmd bash: ok\n'

printf '\n=== 3. tool resolution (jq may be absent) ===\n'
if tool="$(dsh::core::tool jq 2>/dev/null)"; then
  printf 'jq resolved to: %s\n' "$tool"
else
  printf 'jq unavailable; code=%s (no silent fallback)\n' "$?"
fi

printf '\n=== 4. explicit errors, never exit ===\n'
if ! dsh::core::fail "$DSH_RC_USAGE" 'example: expected failure with %1$s' argument; then
  printf 'fail returned code %s and the script continues\n' "$DSH_RC_USAGE"
fi

printf '\n=== 5. warn once and dry run ===\n'
dsh::core::warn_once example-key '%1$s' 'first warning'
dsh::core::warn_once example-key '%1$s' 'suppressed duplicate'
printf 'dry_run with unset flag: %s\n' "$(dsh::core::dry_run && printf yes || printf no)"
DARWIN_SH_DRY_RUN=1
printf 'dry_run with DARWIN_SH_DRY_RUN=1: %s\n' "$(dsh::core::dry_run && printf yes || printf no)"
unset DARWIN_SH_DRY_RUN

printf '\n=== 6. i18n at runtime ===\n'
dsh::i18n::set_lang en
printf 'en: %s\n' "$(dsh::i18n::t 'dsh::notify: completed')"
dsh::i18n::set_lang zh
printf 'zh: %s\n' "$(dsh::i18n::t 'dsh::notify: completed')"
dsh::i18n::set_lang auto

printf '\n=== 7. terminal colours and logging ===\n'
printf 'stderr coloured: %s\n' "$(dsh::terminal::enabled stderr && printf yes || printf no)"
dsh::log::configure --name example --stderr-only --level INFO
dsh::log::info 'structured log line from example'

printf '\nOK: quickstart completed\n'
