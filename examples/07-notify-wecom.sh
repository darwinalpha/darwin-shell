#!/usr/bin/env bash
# Pluggable notification transport with length policy and correct JSON escaping.
# This example writes the payload to a file; it never calls a real webhook.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd -P)"
if [[ -z "${DARWIN_SH_LIB_DIR:-}" ]]; then
  DARWIN_SH_LIB_DIR="$REPO_ROOT/src/darwin_shell/share"
  export DARWIN_SH_LIB_DIR
fi
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use i18n core notify stats

export DARWIN_SH_TMPDIR="${DARWIN_SH_TMPDIR:-/tmp}"
WORK_DIR="$(mktemp -d "$DARWIN_SH_TMPDIR/dsh-example-notify.XXXXXX")"
trap 'rm -rf -- "$WORK_DIR"' EXIT
PAYLOAD_FILE="$WORK_DIR/payload.json"

# Transport contract: <event> <name> on argv, full message on stdin.
# jq is preferred for escaping; the pure-bash fallback keeps this example
# runnable on hosts without jq (real adapters should use jq unconditionally).
_json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}
_wecom_transport() {
  local event="$1" name="$2" message payload
  message="$(cat)"
  if dsh::core::have_cmd jq; then
    payload="$(jq -n --arg content "$message" \
      '{msgtype:"text",text:{content:$content}}')"
  else
    payload="$(printf '{"msgtype":"text","text":{"content":"%s"}}' \
      "$(_json_escape "$message")")"
  fi
  printf '%s\n' "$payload" > "$PAYLOAD_FILE"
  printf 'transport=%s event=%s payload_bytes=%s\n' \
    "$name" "$event" "${#payload}"
  return 0
}

printf '=== 1. register a transport with a declared capacity ===\n'
dsh::notify::transport::register wecom _wecom_transport --limit 120
dsh::notify::configure --max-chars 0 --head-lines 4 --tail-lines 2 \
  --label failed='失败任务' --label error='错误信息'

printf '\n=== 2. render is data-driven and does not send ===\n'
dsh::notify::render done script=fetch success=98 fail=2 \
  "list:failed=source=A" "msg:error=connection reset" \
  report=/data/stats/fetch.json

printf '\n=== 3. send applies the transport limit and keeps head + tail ===\n'
ARGS=(script=fetch success=98 fail=2)
for i in $(seq 1 12); do ARGS+=("msg:error=error-line-$i"); done
dsh::notify::send done "${ARGS[@]}"
printf 'payload content:\n'
cat "$PAYLOAD_FILE"
printf '\n'

printf '\n=== 4. adapt stats::result without a glue script ===\n'
dsh::stats::init --dims 'success,fail'
dsh::stats::record success 9
dsh::stats::record fail 2
dsh::stats::list failed 'job-A' 'job-B'
dsh::stats::message error 'timeout'
declare -A RESULT=()
dsh::stats::result --into RESULT
dsh::notify::from_result RESULT --event done --transport wecom
printf 'payload content:\n'
cat "$PAYLOAD_FILE"
printf '\n'

printf '\n=== 5. runtime language switch ===\n'
dsh::i18n::set_lang zh
dsh::notify::render done script=获取 status=partial success=1
dsh::i18n::set_lang auto

printf '\nOK: notify completed (no network request was made)\n'
