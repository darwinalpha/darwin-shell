# darwin-fetch shell code walkthrough

English · [简体中文](https://github.com/darwinalpha/darwin-shell/blob/main/docs/shell-code-walkthrough.cn.md)

Scope: `darwin-fetch/scripts/*.sh`, `scripts/lib/*.sh`, `scripts/utils/*.sh` — 35 shell files, 11,681 lines. This document records what exists, which parts are genuinely reusable, and which parts are accidents of one project. It is the evidence base for `design.md`.

## 1. Inventory

| Layer | Files | Lines | Role |
|---|---|---:|---|
| Bootstrap | `lib/bootstrap.sh` | 57 | Sources 15 libraries, defines `bootstrap_init` (cd + mount check + venv) |
| Base env | `lib/common.sh` | 102 | Paths (`PROJECT_DIR`/`DATA_DIR`/`LIB_DIR`), colors, `.env` loading, `fatal`/`print_*` |
| Logging | `lib/log.sh` | 107 | 5 levels, file + stderr, `LOG_FILE` per entry/pid |
| JSON | `lib/json.sh` | 115 | `jq` wrappers: get/get_raw/get_num/write/valid/exists |
| Types | `lib/types.sh` | 225 | Parses `cmd --list_types` into `source:category:type:k=v,...`; filters |
| Dates | `lib/dates.sh` | 362 | Date format conversion, GNU/BSD `date`, trade-day queries with cached Python CLI |
| CLI | `lib/cli.sh` | 257 | Common flags, date/mouth mutual exclusion, unknown-arg passthrough |
| Utils | `lib/utils.sh` | 218 | File ops, `.env` read, venv activation, **flock lock**, cleanup trap |
| Done | `lib/done.sh` | 109 | Checkpoint path construction, complete/fail/skip markers |
| Wrapper | `lib/wrapper.sh` | 112 | Rebuild command, atomic manifest write, minimal fail/done manifest |
| Runner | `lib/runner.sh` | 124 | Single task: retry with backoff, timeout/proxy, exit-code classification |
| Batch | `lib/batch.sh` | 488 | Grouped parallel + three-level loop (`outer × middle × inner`) with limits |
| Worker | `lib/worker.sh` | 389 | Flat task list + bounded concurrency + rc collection via files |
| Stats | `lib/stats.sh` | 451 | Counters/messages, cross-process aggregation, JSON persistence, cleanup trap |
| Notify | `lib/notify.sh` | 473 | Notification protocol, Chinese formatting, WeCom webhook transport |
| Proxy | `lib/proxy.sh` | 147 | gost background service + env vars + trap coordination |
| Timeout | `lib/timeout.sh` | 59 | `timeout --kill-after` wrapper, exit-code descriptions |
| Mount | `lib/mount.sh` | 50 | Data-volume marker check, container detection |
| Fetch domain | `lib/fetch_common.sh`, `lib/fetch_command.sh`, `loop.sh` | 809 + 206 + 155 | Type matching, item providers, checkpoint-based pending diff, task building |
| Clean domain | `lib/clean_common.sh` | 734 | Pattern DSL, `--all/--newer/--change` diff strategies, hash comparison |
| Select domain | `lib/select_common.sh` | 715 | Two-stage diff scan, dependency mtime, worker handler |
| Entry scripts | `fetch_batch.sh`, `clean_batch.sh`, `select_batch.sh`, `migrate.sh` | 314 + 246 + 94 + 179 | Compose libs, parse staged args, call schedulers |
| Wrappers | `fetch_wrapper.sh`, `clean_wrapper.sh`, `select_wrapper.sh` | 229 + 192 + 192 | Idempotency, temp manifest, atomic commit, rc→marker mapping |
| Utilities | `check_fetch.sh`, `slice_hist.sh`, `merge_symbol.sh`, `fix_done_path.sh`, `match_fetch.sh`, `add_cmd.sh`, `parquet2csv.sh` | 3,811 | Operational one-off tools; limited reuse value |

## 2. Execution model

```
batch entry
  ├─ bootstrap_init            cd / mount / venv
  ├─ stats_init + register_cleanup   (trap EXIT INT TERM)
  ├─ staged CLI parsing        common → domain → remaining passthrough
  ├─ discovery                 types / find done / scan parquet
  └─ scheduler
       ├─ fetch:  batch_parallel (source groups) → batch_run (3 levels) → run_task → wrapper → Python
       └─ clean/select: worker_init → task file → worker_run → handler → wrapper → Python
  EXIT trap: stop children → merge cross-process stats → persist JSON → hooks → notify
```

Exit-code protocol (already de facto standardized, worth preserving):

| rc | Meaning | Retry | Counts as failure |
|---:|---|---|---|
| 0 | success / empty result | no | no |
| 1 | business failure | no | yes |
| 2 | configuration error | no | yes |
| 3 | transient (rate limit / network) | yes (backoff) | yes |
| 4 | authentication failure | no | yes |
| 5 | skipped (source unsupported) | no | no |
| 6 | output already exists | no | no |
| 7 | another instance holds the lock | no | no |
| 124 | timeout | no | yes |
| 130 | interrupted | no | no |

## 3. Genuinely reusable mechanics

These are not boilerplate; each encodes a non-obvious correctness property.

1. **Lock by resource, not by arguments** (`fetch_wrapper.sh:120-126`, `utils.sh:110-140`). The lock key is a hash of the target manifest. Dynamic fd (`exec {fd}>...`) avoids silently releasing an earlier lock when the same process locks twice. Lock files must never be deleted — the semantics live on the inode; deleting the path allows two holders. Comments explain why; keep them.
2. **Atomic JSON commit** (`wrapper.sh:52-64`, `fetch_command.sh:195-199`). Write temp → `jq` → `mv`. Readers never see partial JSON.
3. **Cached CLI calls** (`dates.sh:93-133`). Hash arguments → cache file; write temp output and stderr separately, only promote non-empty successful output, atomic `mv`. Generalizable to any expensive deterministic command.
4. **Cross-process stats** (`stats.sh:18-25, 162-231`). Subshell changes cannot return to the parent, so each subshell serializes counters to `${BASHPID}.stats` on EXIT; the parent merges. This is the right answer for Bash aggregation.
5. **Notification protocol** (`notify.sh:1-21`). `notify_send <event> [key=value | list:key=value | msg:level=text]` decouples producers from formatting and transport. The formatter is the only place that knows Chinese labels and display caps.
6. **Pattern DSL** (`clean_common.sh:8-15, 368-460`). `fixed` / `re:` / `glob:` / `exact:` compiled into `find -regex`; filters pushed down to `find` instead of post-processing. Good design, domain-neutral in shape.
7. **Bounded concurrency with serial fast path** (`worker.sh:328-353`). `max_parallel=1` skips `jobs`/`wait -n` entirely; rc files avoid ARG_MAX and subshell state loss.
8. **Staged CLI parsing with passthrough** (`cli.sh`, `fetch_batch.sh:229-267`). Common flags consumed first, domain flags second, unknown flags forwarded untouched to the Python command.

## 4. Problems that must not be copied

| # | Problem | Evidence | Consequence |
|---:|---|---|---|
| 1 | Library mutates caller shell with `set -e` / `set -u` | `common.sh:5-6` | Sourcing a library silently changes control flow; `set -u` breaks `"${arr[@]}"` on empty arrays in older Bash |
| 2 | Trap overwrite | `utils.sh:217`, `stats.sh:435`, `proxy.sh:85-93` | Three modules each assign `trap cleanup EXIT INT TERM`. Last one wins; `proxy.sh` contains a special-case check for `_STATS_NOTIFY_FUNC` to avoid losing stats — a symptom of a missing trap manager |
| 3 | Three overlapping schedulers | `batch.sh`, `worker.sh`, `runner.sh` | `batch_parallel`, `batch_run`, `worker_run` implement limit/failure/concurrency semantics three times with different flag names (`--max_failures` vs `--max-failures`, `--limit_inner` vs none) |
| 4 | String commands + `eval` | `runner.sh:61-77`, `timeout.sh:24,40`, `proxy.sh:135-146` | Word splitting and injection risk; arguments containing spaces/quotes can break or execute unintended code |
| 5 | Inconsistent source guards | `common.sh:14` vs `worker.sh:56-60` vs `notify.sh:26-28` | Some only set a flag, some check-and-return; reload behavior differs |
| 6 | Global namespace sprawl | `ENTRY_BASE`, `CURRENT_SOURCE`, `_BATCH_*`, `STATS*`, `FETCH_*`, `SELECT_*`, `MAX_PARALLEL` | Sourcing two domain libs in one process can collide; `MAX_PARALLEL` default is set by whichever domain loads last |
| 7 | Hand-rolled `.env` parser | `common.sh:57-81` | `xargs` + `sed` mangling of values with spaces, `#`, or quotes; uses indirect expansion on untrusted key names |
| 8 | Business concepts inside "generic" libs | `dates.sh` trade calendar, `loop.sh` CSV symbols, `types.sh` type catalog, `mount.sh` data volume | A different product cannot reuse `dates.sh` without dragging in `trade_dates.py` and SSE/HKEX/NYSE |
| 9 | Relative `DONE_DIR="data/done"` | `done.sh:44` | Correctness depends on `cd "$PROJECT_DIR"` happening elsewhere (`bootstrap_init`) |
| 10 | No shell tests | repository has `tests/` for Python only | Refactors of 11k lines of shell have no regression net |
| 11 | Busy polling | `batch.sh:190-206` `sleep 0.2` loop | Wakes continuously; `wait -n` already available in worker.sh |
| 12 | Hard-coded Linux paths | `/tmp/darwin_*`, `find /tmp`, `flock`, `timeout` | Git Bash degrades to "no lock / no timeout" — silent weakening of safety guarantees |

## 5. Boundary proposal

Keep out of the generic library (these are `darwin-fetch` business assets):

- `types.sh` / `loop.sh` / `fetch_command.sh` — type catalog and symbol providers
- trade calendar (`trade_dates.py`, SSE/HKEX/NYSE, cutoff hours)
- `fetch_common.sh` / `clean_common.sh` / `select_common.sh` — stage orchestration
- proxy implementation (gost) and mount policy (data volume marker)
- `--cat`, `--raw_type`, `--clean_type`, `date_key`, `item_arg` vocabulary

Bring in, after generalization:

- env/paths/colors, logging, JSON helpers, CLI parsing primitives, date *format* helpers (not calendar)
- filesystem + atomic writes, source guard, cache-call, lock
- process execution (timeout, retry, cleanup/trap registry)
- one unified scheduler
- checkpoint/marker store (layout becomes a parameter)
- stats collector + notifier protocol (transport injected)
- compatibility shims for legacy function names

The detailed API, packaging and migration plan are in `design.md`.
