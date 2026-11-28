# darwin-shell examples

English · [简体中文](README.cn.md)

Seven independent, runnable bash scripts. Each one demonstrates one concern of
the library and can be executed on its own. They do not call real webhooks,
install library traps, or leave files behind outside the system temp directory.

## Prerequisites

| Requirement | Why | Notes |
|---|---|---|
| Bash 4.0+ | nameref, associative arrays, `wait -n` | `darwin-sh doctor` verifies the major version |
| Python package or repository checkout | locates the shell modules | examples fall back to `../src/darwin_shell/share` |
| `timeout` | only for `05-scheduling.sh` | absent host: that one subsection is skipped |
| `jq` and `flock` | optional | examples inject deterministic stubs when absent |

The scripts use `set -euo pipefail`. This is a **caller** choice: the library
never sets shell options, never installs a trap, and never calls `exit`.

## Running

Run from any directory; each script resolves its own path:

```bash
bash examples/01-quickstart.sh
bash examples/02-env-and-cli.sh
bash examples/03-files-and-json.sh
bash examples/04-datetime-and-lock.sh
bash examples/05-scheduling.sh
bash examples/06-checkpoint-and-stats.sh
bash examples/07-notify-wecom.sh
```

To run all of them and stop at the first failure:

```bash
for f in examples/*.sh; do bash "$f" || exit 1; done
```

A zero exit code means every assertion in the script passed. Non-zero exit
codes are explicit (`exit 10`, `exit 11`, ...) so you can identify the failed
check from the script source.

If the library is installed elsewhere, point the scripts at it:

```bash
export DARWIN_SH_LIB_DIR="$(darwin-sh lib)"
bash examples/01-quickstart.sh
```

All temporary directories are created under `${DARWIN_SH_TMPDIR:-/tmp}` and
removed by a **caller-side** `EXIT` trap. Set `DARWIN_SH_TMPDIR` if `/tmp` is
not writable.

## Script index

| Script | Concern | Public APIs exercised |
|---|---|---|
| `01-quickstart.sh` | bootstrap, dependency checks, i18n, logging | `dsh::use`, `core::have_cmd`, `core::require_cmd`, `core::tool`, `core::fail`, `core::warn_once`, `core::dry_run`, `i18n::set_lang`, `i18n::t`, `terminal::enabled`, `log::configure`, `log::info` |
| `02-env-and-cli.sh` | dotenv parsing and declarative CLI parsing | `env::parse`, `env::load`, `env::get`, `env::has`, `env::require`, `cli::spec`, `cli::flag`, `cli::value`, `cli::mutex`, `cli::help`, `cli::run`, `cli::remaining_append` |
| `03-files-and-json.sh` | file primitives and atomic JSON updates | `file::size`, `file::count`, `file::is_empty`, `file::atomic_write`, `file::temp_dir`, `file::prune_stale`, `json::exists`, `json::valid`, `json::get`, `json::get_raw`, `json::set` |
| `04-datetime-and-lock.sh` | calendar validation and inode locks | `datetime::now`, `datetime::stamp`, `datetime::today`, `datetime::to_compact`, `datetime::to_standard`, `datetime::normalize`, `datetime::valid`, `datetime::compare`, `datetime::add`, `datetime::month_range`, `lock::acquire`, `lock::release`, `lock::with_lock`, `lock::prune_stale` |
| `05-scheduling.sh` | bounded concurrency and structured scheduling | `process::parallel`, `process::run_timeout`, `process::spawn`, `process::alive`, `process::stop`, `sched::run` in all three modes |
| `06-checkpoint-and-stats.sh` | four-state markers and statistics | `checkpoint::configure`, `checkpoint::path`, `checkpoint::mark`, `checkpoint::state`, `checkpoint::read`, `checkpoint::clear`, `stats::init`, `stats::record`, `stats::add`, `stats::list`, `stats::message`, `stats::get`, `stats::result`, `stats::flush`, `stats::merge`, `stats::dump_json` |
| `07-notify-wecom.sh` | pluggable transport and length policy | `notify::transport::register`, `notify::configure`, `notify::render`, `notify::send`, `notify::from_result`, `stats::result` |

## 01-quickstart.sh

Demonstrates that sourcing is inert and that all diagnostics are explicit.
Key output:

```text
bash option flags: ehuB (unchanged by sourcing)
traps installed by library: 0
jq unavailable; code=3 (no silent fallback)
dsh: error: example: expected failure with argument
fail returned code 2 and the script continues
```

Points to notice:

- `dsh::core::tool jq` fails with code 3 when the tool is missing. There is no
  silent fallback hidden inside the library.
- `dsh::core::fail` writes to stderr and returns the given code; it never exits.
- `dsh::core::warn_once` suppresses the second warning for the same key.
- `dsh::i18n::set_lang zh` switches help and diagnostics at runtime; `auto`
  restores locale detection.

## 02-env-and-cli.sh

Writes a small `.env` file containing an `export` prefix, single and double
quotes, an inline comment, an empty value and a duplicate key. It then shows
that `parse` keeps the first duplicate and `load` does not overwrite variables
that already exist.

The CLI section declares a spec instead of writing a `while/case` parser:

```bash
dsh::cli::spec demo
dsh::cli::value demo date --short d --into OPT_DATE --required \
  --check check_positive_int --help 'Numeric date, e.g. 20261128'
dsh::cli::mutex demo date month
dsh::cli::run demo --date 20261128 --limit 3 --verbose -- passthrough-a --raw
```

`--` ends option parsing; everything after it lands in `DSH_CLI_REMAINING` and
is copied into a caller-owned array with `cli::remaining_append`. Supplying both
`--date` and `--month` returns code 2 through the mutex declaration.

## 03-files-and-json.sh

Shows atomic writes from stdin and the `stat` fallbacks for file size. The
stale-file example uses `--dry-run`, so the old file survives.

`jq` is absent on many hosts, so the script injects a shell function through
`DARWIN_SH_TOOL_JQ`. The stub records every argv and returns deterministic JSON.
This demonstrates two contracts at once:

- `json::get` does not inject `// empty`; a legitimate `false` is preserved.
- `json::set` passes values with `--arg K=V`, never by interpolating them into
  the filter string, and only replaces the target after jq succeeds.

## 04-datetime-and-lock.sh

`DARWIN_SH_NOW` freezes the clock so `now`, `stamp` and `today` are reproducible.
The example then rejects `2026-02-30` (real calendar validation, not a regex)
and prints GNU/BSD-independent date arithmetic.

Locking uses an injected `flock` stub that records argv. Important semantics
shown here:

- the lock belongs to an open inode, not to a path;
- `release` closes the fd and never deletes the lock file;
- `with_lock` wraps acquire and release around one command;
- `prune_stale --dry-run` only prints candidates.

## 05-scheduling.sh

Four task files are created in a temporary directory. The example runs:

1. `process::parallel` with `--max-parallel 2`, `--skip-codes 5` and
   `--max-failures 3`;
2. `sched::run --mode flat`, which delegates to `process::parallel`;
3. `sched::run --mode grouped` with start/end hooks;
4. `sched::run --mode nested` with `--limit-outer`, `--limit-middle` and
   `--limit-inner`.

`process::parallel` and `sched::run` return 1 when any task fails. The example
captures that status with `if ! ...; then` so the caller keeps control under
`set -e`. Statistics are returned through `--into` as an associative array:

```text
total=4 ok=2 skip=1 fail=1
```

The final section starts a background command, probes it with `alive`, and
terminates it with `stop` (TERM, wait, KILL). No trap is installed by the
library.

## 06-checkpoint-and-stats.sh

Marks one unit through all four states: `done`, `fail`, `empty`, and cleared.
Each state has a distinct physical file prefix, so `state` never needs to read
JSON to decide the status.

`retry_count` is deliberately absent from the library. The example writes it
inside `--json` when marking `fail`; the caller owns the read-modify-write
semantics.

The stats section demonstrates:

- counters and lists accept arbitrary text, including embedded newlines;
- `result --into` returns a flat `counter.*`, `list.*`, `msg.*` array;
- `flush` writes NUL-delimited records named after `BASHPID`;
- `merge` folds them back into local state and removes only the merged files;
- `dump_json` uses jq for correct string escaping, injected here as a stub.

## 07-notify-wecom.sh

Registers a transport that reads the complete message from stdin and writes a
webhook-shaped JSON payload to a file. No network request is made.

The transport declares `--limit 120`. Twelve error lines exceed it, so `send`
keeps the head and tail and inserts an omission marker. The line

```text
transport=wecom event=done payload_bytes=164
```

comes from the transport function, not from the library. The library itself
never writes to stdout during `send`.

JSON escaping prefers `jq -n --arg content "$message"`. A pure-bash fallback
keeps the example runnable without jq; production adapters should use jq
unconditionally because the fallback only escapes quotes, backslashes and the
three common control characters.

The last section converts a `stats::result` array with `notify::from_result`
and switches the renderer to Chinese at runtime.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `bootstrap.sh: No such file` | `DARWIN_SH_LIB_DIR` points elsewhere | unset it, or set it to `darwin-sh lib` |
| `timeout: failed to run command` | system `timeout` too old | update coreutils; `run_timeout` no longer passes a trailing `--` |
| `flock unavailable` | host has no `flock` | expected; `04` injects a stub |
| CRLF warnings from Git | platform auto-conversion | `.gitattributes` and `.editorconfig` force LF |
| message truncated unexpectedly | transport `--limit` or `configure --max-chars` | set either to `0` for unlimited |
