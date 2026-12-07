#share/worker.sh
# worker.sh - resident Python worker client + lifecycle (bash side).
#
# WHY
#   Every wrapper in a pipeline pays a cold Python start (and, for data
#   sources, an SDK import plus a login) *per unit*. The checkpoint contract
#   stays where it is (the wrapper owns done/fail records); only the Python
#   call becomes a request to a process that is already warm.
#
#   The server side is language-agnostic on purpose:
#   ``python -m darwin_shell.worker_server --dir D --name N --handler m:f``
#   so fetch, clean, select and derive can all reuse it -- each supplies its
#   own handler.
#
# TRANSPORT
#   Spool files under ``<dir>/<name>/``:
#       req/000000123.req   request payload (any text)
#       res/000000123.res   response payload
#       res/000000123.err   handler raised (response file is still written)
#       pid / ready / stop / exit
#   File spool rather than a socket: works on Windows/Git Bash and needs no
#   listening port (sandboxes and CI often forbid one). The cost is polling;
#   on Git Bash ``sleep`` granularity is ~0.1 s, on Linux ~10 ms -- both far
#   below a cold Python start.
#
# USAGE
#   dsh::worker::start <name> --dir DIR --cmd "python -m ..." [--max-units N]
#                       [--max-age S] [--idle-timeout S] [--wait-ready S]
#   dsh::worker::request <name> --dir DIR --payload TEXT [--timeout S] [--into VAR]
#   dsh::worker::stop <name> --dir DIR [--wait S]
#   dsh::worker::alive <name> --dir DIR
#   dsh::worker::base <name> --dir DIR
#
# REQUEST EXIT CODES
#   0 response available (printed, or stored via --into)
#   7 timed out waiting for the response
#   8 the handler raised (``.err`` has the message; nothing is printed)
#   9 the worker is not running (ready/pid missing or stale)

if [ -n "${_DSH_WORKER_LOADED:-}" ]; then
  return 0 2>/dev/null || true
fi
_DSH_WORKER_LOADED=1

_dsh_private_worker_help() {
  cat <<'EOF'
Usage:
  dsh::worker::start <name> --dir DIR --cmd "python -m ..." [options]
  dsh::worker::request <name> --dir DIR --payload TEXT [--timeout S] [--into VAR]
  dsh::worker::stop <name> --dir DIR [--wait S]
  dsh::worker::alive <name> --dir DIR
  dsh::worker::base <name> --dir DIR

Options for start:
  --max-units N        server exits after N requests
  --max-age S          server exits after S seconds
  --idle-timeout S     server exits after S idle seconds
  --wait-ready S       how long to wait for the ready file (default 60)
EOF
}

_dsh_private_worker_dir() {
  local name="$1" dir="$2"
  printf '%s/%s' "${dir%/}" "$name"
}

# 0 when the spool says the server is up and its pid is alive.
dsh::worker::alive() {
  local name="${1:-}" dir="" base pid
  if [ "$name" = "--help" ]; then _dsh_private_worker_help; return 0; fi
  shift || true
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dir) dir="${2:-}"; shift 2 ;;
      *) printf 'dsh::worker::alive: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  [ -n "$name" ] || { printf 'dsh::worker::alive: missing <name>\n' >&2; return 2; }
  [ -n "$dir" ] || { printf 'dsh::worker::alive: missing --dir\n' >&2; return 2; }
  base="$(_dsh_private_worker_dir "$name" "$dir")"
  [ -f "$base/ready" ] || return 1
  # $(<file) is a bash builtin: reading the pid must not spawn `cat`.
  pid=""
  [ -f "$base/pid" ] && pid="$(<"$base/pid")"
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  return 0
}

dsh::worker::base() {  # <name> --dir DIR
  local name="${1:-}" dir=""
  shift || true
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dir) dir="${2:-}"; shift 2 ;;
      *) printf 'dsh::worker::base: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  _dsh_private_worker_dir "$name" "$dir"
}

# Start (or adopt) a worker. Returns 0 when it is ready to serve.
dsh::worker::start() {
  local name="${1:-}"
  if [ "$name" = "--help" ] || [ -z "$name" ]; then _dsh_private_worker_help; [ -n "$name" ] || return 2; return 0; fi
  shift
  local dir="" cmd="" max_units="" max_age="" idle_timeout="" wait_ready=60
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dir) dir="${2:-}"; shift 2 ;;
      --cmd) cmd="${2:-}"; shift 2 ;;
      --max-units) max_units="${2:-}"; shift 2 ;;
      --max-age) max_age="${2:-}"; shift 2 ;;
      --idle-timeout) idle_timeout="${2:-}"; shift 2 ;;
      --wait-ready) wait_ready="${2:-}"; shift 2 ;;
      *) printf 'dsh::worker::start: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  [ -n "$dir" ] || { printf 'dsh::worker::start: missing --dir\n' >&2; return 2; }
  [ -n "$cmd" ] || { printf 'dsh::worker::start: missing --cmd\n' >&2; return 2; }

  local base; base="$(_dsh_private_worker_dir "$name" "$dir")"
  mkdir -p "$base/req" "$base/res" || return 3

  if dsh::worker::alive "$name" --dir "$dir"; then
    return 0
  fi
  # A previous run may have left a stale ready/pid/exit; clear them so the
  # readiness wait below cannot be satisfied by the dead instance.
  rm -f "$base/ready" "$base/pid" "$base/pid.python" "$base/exit" "$base/stop"

  local -a extra=()
  [ -n "$max_units" ] && extra+=(--max-units "$max_units")
  [ -n "$max_age" ] && extra+=(--max-age "$max_age")
  [ -n "$idle_timeout" ] && extra+=(--idle-timeout "$idle_timeout")

  # shellcheck disable=SC2086  # $cmd is a command word list on purpose
  $cmd --dir "$dir" --name "$name" "${extra[@]}" >"$base/log" 2>&1 &
  local pid=$!
  printf '%s\n' "$pid" > "$base/pid"

  local deadline=$(( $(date +%s) + wait_ready ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    if [ -f "$base/ready" ]; then
      return 0
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
      local tail_log=""
      [ -f "$base/log" ] && tail_log="$(tail -n 3 "$base/log" 2>/dev/null)"
      printf 'dsh::worker::start: %s died before ready%s\n' "$name" "${tail_log:+: $tail_log}" >&2
      return 3
    fi
    sleep 0.05
  done
  printf 'dsh::worker::start: %s not ready after %ss\n' "$name" "$wait_ready" >&2
  return 7
}

# Send one request and wait for its response.
dsh::worker::request() {
  local name="${1:-}"
  if [ "$name" = "--help" ] || [ -z "$name" ]; then _dsh_private_worker_help; [ -n "$name" ] || return 2; return 0; fi
  shift
  local dir="" payload="" timeout=120 into=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dir) dir="${2:-}"; shift 2 ;;
      --payload) payload="${2:-}"; shift 2 ;;
      --timeout) timeout="${2:-}"; shift 2 ;;
      --into) into="${2:-}"; shift 2 ;;
      *) printf 'dsh::worker::request: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  [ -n "$dir" ] || { printf 'dsh::worker::request: missing --dir\n' >&2; return 2; }

  local base; base="$(_dsh_private_worker_dir "$name" "$dir")"
  if ! dsh::worker::alive "$name" --dir "$dir"; then
    return 9
  fi

  # Nanosecond timestamp as id: sorts by arrival and cannot collide across
  # concurrent wrappers. $EPOCHREALTIME is a bash builtin -- forking `date`
  # here would add ~40 ms per request, and per *poll* if used in the loop.
  local stamp="${EPOCHREALTIME:-}"
  local id="${stamp//[^0-9]/}"
  local tmp="$base/req/${id}.req.tmp"
  printf '%s' "$payload" > "$tmp" || return 3
  mv -f "$tmp" "$base/req/${id}.req" || return 3

  local res="$base/res/${id}.res" err="$base/res/${id}.err"
  local deadline=$(( SECONDS + timeout ))
  local polls=0
  while :; do
    if [ -f "$res" ]; then
      if [ -f "$err" ]; then
        local msg; msg="$(<"$err")"
        printf 'dsh::worker::request: %s handler error: %s\n' "$name" "$msg" >&2
        return 8
      fi
      # Read only: the server owns retention (RESPONSE_RETENTION). Deleting
      # here cost a process spawn per request on the caller's critical path.
      local response; response="$(<"$res")"
      if [ -n "$into" ]; then
        printf -v "$into" '%s' "$response"
      else
        printf '%s\n' "$response"
      fi
      return 0
    fi
    pid=""
    [ -f "$base/pid" ] && pid="$(<"$base/pid")"
    if ! kill -0 "${pid:-0}" 2>/dev/null; then
      printf 'dsh::worker::request: %s died while serving %s\n' "$name" "$id" >&2
      return 9
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      printf 'dsh::worker::request: %s timed out after %ss (request %s)\n' "$name" "$timeout" "$id" >&2
      return 7
    fi
    # 10 ms on Linux; Git Bash rounds up (~0.15 s), still far below a cold
    # python start. Poll counter keeps a pathological busy loop out of the way.
    polls=$((polls + 1))
    sleep 0.01
  done
}

# Ask the worker to exit and wait for it (best effort, never fails the caller).
dsh::worker::stop() {
  local name="${1:-}"
  if [ "$name" = "--help" ] || [ -z "$name" ]; then _dsh_private_worker_help; [ -n "$name" ] || return 2; return 0; fi
  shift
  local dir="" wait=10
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dir) dir="${2:-}"; shift 2 ;;
      --wait) wait="${2:-}"; shift 2 ;;
      *) printf 'dsh::worker::stop: unknown option: %s\n' "$1" >&2; return 2 ;;
    esac
  done
  local base; base="$(_dsh_private_worker_dir "$name" "$dir")"
  [ -d "$base" ] || return 0
  : > "$base/stop"
  local pid=""
  [ -f "$base/pid" ] && pid="$(<"$base/pid")"
  local deadline=$(( $(date +%s) + wait ))
  if [ -n "$pid" ]; then
    while [ "$(date +%s)" -lt "$deadline" ] && kill -0 "$pid" 2>/dev/null; do
      sleep 0.02
    done
    kill -0 "$pid" 2>/dev/null && kill "$pid" 2>/dev/null
  fi
  rm -f "$base/ready" "$base/pid" "$base/stop"
  return 0
}
