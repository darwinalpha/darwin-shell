# darwin-shell

English · [简体中文](README.cn.md)

**Status: all 17 modules shipped, 198 contract tests passing.**

A reusable Bash 4+ function library extracted from the shell orchestration
layer of `darwin-fetch`. It owns mechanics — loading, errors, i18n, logging,
CLI parsing, files, JSON, dates, locks, processes, scheduling, checkpoints,
statistics and notifications — and deliberately knows nothing about business
domains such as data sources, instruments or trading calendars.

## Why this exists

`darwin-fetch` accumulated 11,681 lines of shell across 35 files. Three
schedulers implemented similar limit/failure semantics with different flag
names; three modules fought over the EXIT trap; a library sourced `set -e` and
`set -u` into every caller; commands were assembled as strings and executed
with `eval`. The extraction is worthwhile only if those problems are solved
rather than relocated.

The resulting rules are strict:

- the library never calls `exit`, installs a trap, or changes shell options;
- callers may use `set -euo pipefail` safely;
- public functions live in `dsh::<module>::<verb>`, private helpers in
  `_dsh_private_<module>_<name>`, configuration in `DARWIN_SH_*`;
- messages are English msgids rendered through `i18n.sh`, with an optional
  Chinese table and runtime language switching;
- external tools are resolved at call time and can be injected for tests.

## Installation

### From a wheel or a source checkout

```bash
uv build
pip install dist/darwin_shell-0.2.0-py3-none-any.whl
darwin-sh doctor
```

### Bootstrap in a shell script

`darwin-sh init` prints a sourceable snippet; it does not modify rc files:

```bash
eval "$(darwin-sh init)"
dsh::use i18n core log cli
```

To copy the modules into a stable directory outside the Python environment:

```bash
eval "$(darwin-sh install --dir ~/.local/share/darwin-shell)"
```

`darwin-sh lib [module]` prints the library directory or one module path.
`darwin-sh version` prints the version. `darwin-sh doctor` checks bash, module
files and the locale table. `darwin-worker` starts the resident worker server
that `dsh::worker::*` talks to.

A repository checkout works without installation:

```bash
export DARWIN_SH_LIB_DIR="$PWD/src/darwin_shell/share"
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use core log
```

## Quick start

```bash
#!/usr/bin/env bash
set -euo pipefail
eval "$(darwin-sh init)"

dsh::use i18n core log cli
dsh::log::configure --name demo --stderr-only --level INFO
dsh::core::require_cmd bash
dsh::log::info 'darwin-shell is ready'

dsh::cli::spec demo
dsh::cli::value demo target --into TARGET --required --help 'Target path'
dsh::cli::run demo --target ./data
printf 'target=%s\n' "$TARGET"
```

`dsh::use` is idempotent and whitelist-based. Modules are never loaded by
implicit side effects, and sourcing them does not create files, directories,
traps or global counters.

## Module reference

| Module | Responsibility | Representative APIs |
|---|---|---|
| `bootstrap.sh` | locate the library and load modules | `dsh::use` |
| `i18n.sh` | msgid rendering, language detection, locale table | `t`, `set_lang`, `lang` |
| `core.sh` | exit codes, dependency checks, tool resolution, dry run | `fail`, `have_cmd`, `require_cmd`, `tool`, `warn_once`, `dry_run` |
| `env.sh` | dotenv parsing and export policy | `parse`, `load`, `get`, `has`, `require` |
| `terminal.sh` | colour policy and ANSI output | `enabled`, `code`, `line`, `info`, `warn`, `error` |
| `log.sh` | levels, formatted stderr and deferred file sink | `configure`, `level`, `file`, `debug`, `info`, `warn`, `error` |
| `cli.sh` | declarative option specs and parser | `spec`, `flag`, `value`, `optional_value`, `mutex`, `help`, `run`, `remaining_append` |
| `file.sh` | size, count, atomic write, temp dirs, stale cleanup | `size`, `count`, `is_empty`, `atomic_write`, `temp_dir`, `prune_stale` |
| `json.sh` | jq-backed reads, writes and atomic updates | `jq`, `valid`, `exists`, `get`, `get_raw`, `set` |
| `datetime.sh` | calendar validation, formatting, arithmetic, month range | `now`, `today`, `valid`, `compare`, `add`, `month_range` |
| `lock.sh` | inode locks with explicit fd lifecycle | `acquire`, `release`, `with_lock`, `prune_stale` |
| `process.sh` | timeout, bounded parallel tasks, process lifecycle | `parallel`, `run_timeout`, `spawn`, `alive`, `stop` |
| `sched.sh` | flat, grouped and nested scheduling | `run --mode ...` |
| `checkpoint.sh` | four-state markers with configurable layout | `configure`, `path`, `state`, `mark`, `read`, `clear` |
| `stats.sh` | counters, lists, messages, cross-process merge, JSON export | `init`, `record`, `result`, `flush`, `merge`, `dump_json` |
| `notify.sh` | data-driven rendering and pluggable transports | `configure`, `render`, `send`, `from_result`, `transport::register` |
| `queue.sh` | file-backed job queue (pending/leased/done/failed) | `init`, `push`, `lease`, `reap`, `ack`, `fail`, `count`, `prune` |
| `worker.sh` | resident worker client over a file spool | `start`, `alive`, `request`, `stop`, `base` |

Full function signatures are available with `dsh::<module>::<verb> --help`.

## Key contracts

### Errors and exit codes

`dsh::core::fail <code> <msgid> [args...]` writes to stderr and returns the
code without exiting. The shared table is:

| Code | Constant | Meaning |
|---|---|---|
| 0 | `DSH_RC_OK` | success |
| 1 | `DSH_RC_FAILURE` | generic failure |
| 2 | `DSH_RC_USAGE` | usage or validation error |
| 3 | `DSH_RC_TRANSIENT` | required tool unavailable |
| 4 | `DSH_RC_AUTH` | reserved |
| 5 | `DSH_RC_SKIP` | skipped work item |
| 6 | `DSH_RC_EXISTS` | target already exists |
| 7 | `DSH_RC_LOCK_BUSY` | lock held by another process |
| 124 | `DSH_RC_TIMEOUT` | timeout expired |
| 130 | `DSH_RC_INTERRUPT` | interrupted |

### Dependency injection

Logical tool names are resolved through `dsh::core::tool`. Override them with
`DARWIN_SH_TOOL_JQ`, `DARWIN_SH_TOOL_FLOCK`, `DARWIN_SH_TOOL_TIMEOUT`, etc.
Missing tools are explicit failures, never silent degradation.

Time and environment are injectable too: `DARWIN_SH_NOW` freezes the clock,
`DARWIN_SH_TZ` scopes a timezone to one child process, `DARWIN_SH_TMPDIR`
selects the temp root, and `DARWIN_SH_LANG` selects the language.

### State ownership

Modules keep state in private associative arrays. `stats::init` and
`checkpoint::configure` must be called explicitly; nothing is initialised at
source time. Results are handed back via `--into VAR` namerefs instead of global
counters or stdout side effects.

### Worker response protocol

A handler returns `<code>` or `<code>\t<line>`. The server reads the first
column as the exit code and decides whether it counts as a failure using
`--fail-codes` (comma list plus ranges, e.g. `1,2,3-4,7`); business codes such
as SKIP/EXISTS stay out of that list and never trip the consecutive-failure
breaker. When `--fail-codes` is omitted the legacy `FAIL\t<code>` prefix is
still recognised, so existing callers keep working. The client passes the
server's response through unchanged.

### Boundaries deliberately kept out

- business rc-to-status mapping, `retry_count`, trading calendars;
- grouped/nested business orchestration beyond `sched.sh`'s generic modes;
- hard-coded webhook clients — callers register transports in `notify.sh`;
- a compatibility shim for the original `darwin-fetch` function names;
- `set -euo pipefail`, traps and `exit` inside library files.

## Examples

See [examples/README.md](examples/README.md) for seven independent runnable
scripts, expected output, prerequisites and troubleshooting. They cover
bootstrap, dotenv + CLI, files + JSON, dates + locks, scheduling, checkpoints +
stats, and a webhook-shaped notification transport with no network access.

## Tests and verification

```bash
uv run pytest -q          # 177 contract tests
uv run darwin-sh doctor
for f in examples/*.sh; do bash "$f" || exit 1; done
uv build
```

Tests are fast and independent. Where a host lacks jq or flock, shell stubs
verify the library's calling contract (argv, exit codes, data flow) rather than
the external binary itself. BSD `date` branches and a real WeCom webhook are
best covered in CI on the respective platforms.

All shipped text files are UTF-8 with LF line endings; `.gitattributes` and
`.editorconfig` enforce this, and the test suite checks for CRLF regressions.

## Documents

- [Design](docs/design.md) — boundaries, API decisions, packaging and migration.
- [Shell code walkthrough](docs/shell-code-walkthrough.md) — evidence from the
  original code and the twelve issues that must not be copied.
- [Examples](examples/README.md) — runnable usage guide.

Both design and walkthrough documents have Chinese counterparts linked from
their first line.

## License

MIT.
