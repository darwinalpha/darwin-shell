# darwin-shell design (v0.1 draft)

English · [简体中文](https://github.com/darwinalpha/darwin-shell/blob/main/docs/design.cn.md)

Status: **implementation in progress.** `bootstrap.sh`, `i18n.sh`, `core.sh`, `env.sh`, `terminal.sh`, `log.sh` and `cli.sh` are shipped; remaining modules are built one at a time.

## 1. Conclusion first

A generic shell function library is justified, but only under three hard constraints:

1. **Extract mechanics, not business.** The library owns *how* to log, lock, retry, schedule, checkpoint and notify. It does not know what a stock, a source, a clean type or a trading day is.
2. **Collapse the three schedulers into one.** Keeping `batch_parallel` + `batch_run` + `worker_run` would preserve the inconsistency we are trying to remove. One scheduler with three modes, one flag vocabulary, one exit-code table.
3. **Never mutate the caller's shell implicitly.** No global `set -euo pipefail`, no unguarded `trap`, no unprefixed globals. Explicit error handling, a trap registry, `dsh::` namespace.

Distribution: **PyPI as the primary channel** (`pip install darwin-shell`, CLI `darwin-sh`), because every sibling library (`darwin-cli`, `darwin-config`, `darwin-logger`, `darwin-cleaner`, `darwin-merger`) already uses that pipeline. The repository layout is also kept compatible with `basher install darwinalpha/darwin-shell` as a zero-Python alternative. No new package manager is invented.

## 2. What the research contributes

| Source | Idea adopted | Idea rejected |
|---|---|---|
| [codeforester/base](https://github.com/codeforester/base) STANDARDS | Module-specific source guards (`_dsh_<module>_sourced=1; readonly ...`); `_` prefix for private names; all-uppercase reserved for exported/constants; **single-file boundary per library**, no chained source-fragment graph; explicit error handling instead of `set -e` | Blunt "all business logic in Python" split — our product genuinely runs shell orchestration |
| [pnguyen215/shell](https://github.com/pnguyen215/shell) conventions | `shell::domain::verb` namespace, every public function has help + `-n` dry-run, generated API reference, install/upgrade/uninstall trio, `doctor` for dependencies | Auto-installing missing system dependencies at runtime; 330-function kitchen sink |
| [basher](https://github.com/basherpm/basher) | Repo-as-package, `include user/repo path` for sourcing, `package.sh` for metadata, `bin/` auto-added to PATH, local `link` for development | Making basher the only install path — it is not part of our current toolchain |
| [bashly](https://github.com/DannyBen/bashly) | YAML-declared CLI → shellcheck/shfmt-clean generated script; separation of "command surface" and "implementation" | Ruby runtime dependency; code generation as a library API |
| ShellCheck / shfmt / Bats / ShellSpec | Static analysis + formatting + fast independent Bats tests in CI; stdout reserved for data, stderr for diagnostics | — |
| setuptools `data-files` / `importlib.resources` / console_scripts | Ship `.sh` files as package data inside the wheel; expose one tiny Python CLI as a path locator | Expecting `pip install` to put arbitrary `.sh` files on PATH by itself |

The decisive packaging insight: a shell library distributed via PyPI does **not** need Python at runtime if the CLI is only used at install/bootstrap time. A project can pin `darwin-shell==0.1.0` in its Python environment, then source a resolved absolute path. In containers where Python already exists (true for `darwin-fetch`), this is free.

## 3. Boundary

### In scope

| Module | Responsibility | Explicitly not |
|---|---|---|
| `i18n.sh` | English msgids + runtime lookup table, `DARWIN_SH_LANG=zh\|en\|auto`, positional placeholders, missing-translation fallback | External gettext, message catalogs from business domains |
| `core.sh` | Environment defaults, error contract, exit-code table, tool resolution/fallback, dry-run probe | Module loading, `.env`, colors, file ops |
| `env.sh` | Safe `.env` parser, `load_env <file>`, `get_env <key> [default]` | Implicit project-root scanning, overriding set variables |
| `terminal.sh` | Color policy (`DARWIN_SH_COLOR`/`NO_COLOR`/TTY), ANSI codes, `printf` line output | Log levels, timestamps, headings |
| `log.sh` | Leveled text logging, lazy file sink, stderr output | Colors/TTY (terminal.sh), JSON, rotation |
| `cli.sh` | Declarative spec (flag/value/optional_value/mutex), parse + generated i18n help, passthrough | Domain flags, validators, date and calendar rules |
| `file.sh` | `file_size`/`count_files`/`is_dir_empty`, atomic replace, temp dirs, stale-file pruning | Data layout |
| `json.sh` | `jq` wrappers, atomic write, validation | Schema validation |
| `datetime.sh` | Format conversion, range iteration, GNU/BSD portability, cache-call primitive | Exchange calendar, cutoff rules |
| `lock.sh` | Resource-keyed `flock`, stale lock reclamation | Retry policy |
| `process.sh` | Timeout, retry with backoff, signal-safe child teardown, **trap registry** | Proxy implementation |
| `sched.sh` | One scheduler: flat / grouped / nested modes, limits, failure circuit-breakers, rc classification | Task semantics |
| `checkpoint.sh` | Marker store: configurable root + layout, done/fail/skip, atomic marker writes | What a "task" means |
| `stats.sh` | Counters + messages, cross-process aggregation, JSON dump | Notification formatting |
| `notify.sh` | Protocol parse, pluggable transport registry, formatting hooks | Hard-coded WeCom |

### Out of scope (stays in `darwin-fetch` or sibling domain libraries)

Type catalog / symbol providers / trade calendar / stage orchestration / gost proxy / mount policy / all `*_common.sh` files / all wrapper scripts / `date_key` and `item_arg` vocabulary.

Rationale, matching the `darwin-cleaner` and `darwin-merger` decisions: **a library boundary is a ownership boundary, not a convenience boundary.** If a function needs to know what a source or a clean type is, it belongs to the caller.

## 4. API shape

### 4.1 Namespace and visibility

- Public: `dsh::<module>::<verb>` — e.g. `dsh::log::info`, `dsh::json::get`, `dsh::sched::run`.
- Private: `_dsh_private_<module>_<name>` — never exported, may change without notice. The word `private` is always explicit.
- Environment/config: `DARWIN_SH_*` (e.g. `DARWIN_SH_LOG_LEVEL`, `DARWIN_SH_LOCK_DIR`).
- Locals: lowercase, `local`, no unprefixed globals outside the module's documented state.
- Public functions carry a short docstring comment and support `--help`; state-changing ones consult `dsh::core::dry_run`.

### 4.2 Loader and guards

```bash
# consumer
eval "$(darwin-sh init --prefix dsh)"   # prints loader definitions only, no execution
dsh::use core log json sched             # explicit, idempotent module load
```

Each module begins with a module-specific guard:

```bash
if [[ -n "${_dsh_private_sched_sourced:-}" ]]; then
  return 0
fi
_dsh_private_sched_sourced=1
readonly _dsh_private_sched_sourced
```

`dsh::use` is a narrowly scoped module loader, not a replacement for `source`: it resolves paths via `DARWIN_SH_LIB_DIR`, applies the guard, and validates module names against a fixed list. `source` remains available for project-owned files.

### 4.3 Explicit error handling

No `set -e`, `set -u`, `set -o pipefail` in library files. Fallible commands are handled with `if` / `case` / `|| return`. One helper enforces the contract:

```bash
dsh::core::fail <code> <message...>  # writes to stderr, returns code; never exit
dsh::core::require_cmd <cmd...>      # explicit dependency check with actionable message
dsh::core::tool <logical>            # resolve a logical tool name; DARWIN_SH_TOOL_<NAME> overrides
dsh::core::warn_once <key> <msg...>  # auditable degradation warning, once per key
```

Exit codes are defined once as `DSH_RC_*` constants in `core.sh`, inherited from current practice: 0 ok, 1 failure, 2 config/usage, 3 transient, 4 auth, 5 skip, 6 exists, 7 lock busy, 124 timeout, 130 interrupt.

### 4.4 Trap registry (replaces three competing traps)

```bash
dsh::process::on_exit <priority> <handler> [args...]
dsh::process::run_traps <exit_code>
```

One `trap 'dsh::process::run_traps $?' EXIT INT TERM` is installed once. Handlers run in descending priority, exactly once even when INT and EXIT both fire, and the original exit code is preserved. `proxy_stop`, stats merge, notification and child teardown become registered handlers instead of fighting over the trap.

### 4.5 Scheduler — one primitive, three modes

```bash
dsh::sched::run \
  --mode flat|grouped|nested \
  --items <file|array-ref> \
  --handler <func> \
  [--groups <file|array-ref>] \
  [--item-provider <func>] \
  [--max-parallel N] \
  [--limit-outer N] [--limit-middle N] [--limit-inner N] \
  [--skip-codes 5,6] [--retry-codes 3] \
  [--max-retries N] [--backoff F] \
  [--fail-fast-code N] [--max-failures N] \
  [--on-group-start FN] [--on-group-end FN] [--on-item-start FN] [--on-item-end FN]
```

Design rules:

- `--items` is a file path (avoids ARG_MAX) or a nameref to an array; `--item-provider` is a callback for dynamic lists.
- Handler signature is always `handler <id> <item...>`; it returns an exit code and **does not call `exit`**.
- One rc-collection mechanism (the current `worker.sh` temp-file approach) serves all modes; serial mode is a fast path.
- Execution counters are returned through a documented result variable (`DSH_SCHED_RESULT` associative array: `ok`, `skip`, `fail`, `total`), not scattered `_BATCH_*` globals.
- No `eval`: commands are arrays. If a string command is unavoidable at the boundary, it is tokenized once with `read -ra` and passed as `"${arr[@]}"`.

### 4.6 Checkpoint store

```bash
dsh::checkpoint::configure --root <dir> --layout '<stage>/<key1>/<key2>/<file>.json' \
                           --skip-prefix skip. --fail-prefix fail.
dsh::checkpoint::path <values...>
dsh::checkpoint::is_done <path>
dsh::checkpoint::mark <path> <done|fail|skip> [json]
dsh::checkpoint::prune <stage> <key> [--older-than days]
```

The current hard-coded `data/done/{stage}/{source}/{type}/{date}/{file}.json` becomes one configuration. The "never delete a live lock/marker path, use atomic replace" reasoning is carried over verbatim in comments.

### 4.7 Notifier transport registry

```bash
dsh::notify::transport::register <name> <func>    # func receives the fully rendered message
dsh::notify::send <event> [key=value|list:key=value|msg:level=text]...
```

WeCom webhook becomes one optional transport registered by the caller, not a hard-coded dependency of `notify.sh`. Formatting can be overridden via a `dsh::notify::formatter::register <event> <func>` hook.

### 4.8 Cache-call primitive

```bash
dsh::core::cached <key> <ttl_seconds> <command> [args...]
```

Hash the argument vector, write output and stderr to separate temp files, promote only on success + non-empty, atomic `mv`. The trade-day cache in `dates.sh` becomes a caller of this primitive rather than an owner of cache logic.

## 5. Installation and management

### 5.1 Primary: PyPI + locator CLI

Package `darwin-shell` contains only:

```text
src/darwin_shell/
├── __init__.py          # __version__, lib_dir()
├── cli.py               # darwin-sh
└── share/               # shipped as package data
    ├── bootstrap.sh
    ├── core.sh
    ├── env.sh
    ├── terminal.sh
    ├── cli.sh
    ├── file.sh
    ├── json.sh
    ├── datetime.sh
    ├── lock.sh
    ├── process.sh
    ├── sched.sh
    ├── checkpoint.sh
    ├── stats.sh
    └── notify.sh
```

`pyproject.toml` mirrors sibling libraries: setuptools backend, `description` in English, `README.md` as readme, `[project.urls]` with `Chinese Documentation`, `[project.scripts] darwin-sh = "darwin_shell.cli:main"`, `[tool.setuptools.package-data]` including `share/*.sh`.

Consumer workflow:

```bash
# pin alongside the other darwin libraries
pip install 'darwin-shell==0.1.0'

# discover paths / verify environment
darwin-sh version
darwin-sh lib sched                 # absolute path to sched.sh
darwin-sh init --prefix dsh         # prints loader definitions
darwin-sh doctor                    # checks bash version, jq, flock, timeout

# in a script
eval "$(darwin-sh init --prefix dsh)"
dsh::use core log sched
```

For a project that does not want a runtime Python dependency, run `darwin-sh install --dir /opt/darwin-shell` once at image-build time; it copies a versioned directory and writes `DARWIN_SH_LIB_DIR` into a shell snippet. Afterwards only `bash` is required.

### 5.2 Secondary: basher-compatible repository

Keep `bin/`, `package.sh` (`BINS`, `DEPS`) and flat `lib/*.sh` names so `basher install darwinalpha/darwin-shell` and `include darwinalpha/darwin-shell lib/sched.sh` work unchanged. Same Git tags, same version number.

### 5.3 Versioning, release, uninstall

- Version appears in exactly three places: `pyproject.toml`, `darwin_shell/__init__.py::__version__`, and the CLI `--version` output. Sync check in CI.
- Release flow identical to siblings: `uv build` → verify wheel contents → git tag `vX.Y.Z` → GitHub Actions publish (OIDC) or local `uv publish --trusted-publishing never` fallback.
- `pip uninstall darwin-shell` or `basher uninstall darwinalpha/darwin-shell`; no files are written into user profiles unless `darwin-sh init` is explicitly installed there.
- English source comments, bilingual README/docs (`README.md` + `README.cn.md`, `docs/*.md` + `*.cn.md`), absolute GitHub blob links for cross-language navigation — same convention as the other four libraries.

## 6. Migration path (incremental, no big-bang)

| Phase | Change | Exit criterion |
|---|---|---|
| 0 | Ship `bootstrap.sh`, `i18n.sh`, `core.sh`, `env.sh`, `terminal.sh`, `log.sh` and `cli.sh`; establish the loading, i18n, error, configuration, terminal, logging and CLI contracts | Contract tests pass; no alias layer is created |
| 1 | Pilot on `clean_batch.sh` / `select_batch.sh`: point `lib/worker.sh` and `lib/stats.sh` at `dsh::sched::run` and the trap registry | Existing batch behavior and statistics identical on a 3-day fixture |
| 2 | Migrate `fetch_batch.sh`: replace three schedulers with `dsh::sched::run --mode nested`, adopt checkpoint store | Pending-set computation and rc counts unchanged |
| 3 | Remove duplicated implementations from `darwin-fetch/scripts/lib/`, keep only domain libs | `darwin-fetch` shell LOC reduced substantially; all Bats tests pass |
| 4 | Publish 1.0, freeze the public `dsh::` API | Public API contract test in CI |

Every phase keeps `darwin-fetch` runnable. Nothing is deleted before its replacement has passed tests.

## 7. Testing and CI

- **Bats** per module, fast and independent: each test sources one module in a fresh process with a temp sandbox, never touches the real home or data directory.
- **Contract tests** in pytest: wheel contains all `share/*.sh`; `darwin-sh lib <m>` resolves; no library file contains `set -e`/`set -u`/`eval`; every public function has a `--help` branch; language-link convention holds.
- **CI**: `shellcheck -x`, `shfmt -d`, `bats tests/`, `pytest`, version-sync check, then release job on tags.
- stdout is data only; diagnostics go to stderr. Tests assert both.

## 8. Decisions (all confirmed 2026-11-28)

1. **Name and namespace.** Confirmed `darwin-shell` / `dsh::`; private helpers use `_dsh_private_<module>_<name>`.
2. **Boundary for checkpoint and notify.** Confirmed: include both, parameterized.
3. **One scheduler vs compatibility facade.** Confirmed: one `dsh::sched::run` with modes; no `compat.sh`, no alias layer.
4. **Distribution channels.** Confirmed: PyPI primary + basher-compatible layout, with a pure-bash runtime path.
5. **Strict mode.** Confirmed: forbidden inside library files; explicit error handling only.
6. **Execution order.** Confirmed: build framework first, then discuss and write one module at a time. `bootstrap.sh`, `i18n.sh`, `core.sh`, `env.sh`, `terminal.sh`, `log.sh` and `cli.sh` are done.
