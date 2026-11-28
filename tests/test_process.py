"""Contract tests for process.sh.

Tests run in fresh bash processes with sandbox directories. Concurrency is
verified with short real tasks; timeout argv is verified with an injected
shell-function stub because the host has GNU timeout.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

from darwin_shell import lib_dir

BASH = shutil.which("bash")


def _posix_path(path: object) -> str:
    cygpath = shutil.which("cygpath")
    if cygpath:
        return subprocess.run(
            [cygpath, "-u", str(path)], capture_output=True, text=True, check=True
        ).stdout.strip()
    return str(path).replace("\\", "/")


def _bash(script: str, extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    if BASH is None:
        raise RuntimeError("bash is required")
    env = os.environ.copy()
    env["DARWIN_SH_LIB_DIR"] = _posix_path(lib_dir())
    env.setdefault("DARWIN_SH_LANG", "en")
    # The host TMPDIR uses a Windows drive prefix; a POSIX temp root keeps
    # rc-file cleanup inside this sandbox and away from delete guards.
    env.setdefault("DARWIN_SH_TMPDIR", "/tmp")
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", script],
        capture_output=True,
        text=True,
        env=env,
        check=False,
    )


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use process || exit 91'

TIMEOUT_STUB = r'''
_dsh_stub_timeout() {
  printf '%s\n' "$*" >> "$DSH_TEST_TIMEOUT_LOG"
  return "${DSH_TEST_TIMEOUT_RC:-0}"
}
DARWIN_SH_TOOL_TIMEOUT=_dsh_stub_timeout
'''


def test_help_and_no_source_side_effects() -> None:
    result = _bash(
        'before="$-"\n'
        + LOAD
        + r'''
after="$-"
[[ "$before" == "$after" ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
for fn in parallel run_timeout spawn alive stop; do
  dsh::process::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 12; }
done
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_parallel_collects_stats_and_honours_skip_codes(tmp_path: Path) -> None:
    tasks = tmp_path / "tasks.txt"
    tasks.write_bytes(b"a\nb\nc\n")
    result = _bash(
        LOAD
        + r'''
my_handler() {
  case "$2" in
    b) return 5 ;;
    c) return 1 ;;
  esac
  return 0
}
declare -A stats=()
dsh::process::parallel --tasks "$DSH_TEST_TASKS" --handler my_handler \
  --max-parallel 2 --skip-codes 5 --into stats
    rc=$?
    [[ "$rc" -eq 1 ]] || exit 10
    [[ "${stats[total]}" == 3 && "${stats[ok]}" == 1 ]] || exit 11
[[ "${stats[skip]}" == 1 && "${stats[fail]}" == 1 ]] || exit 12
echo ok
''',
        {"DSH_TEST_TASKS": _posix_path(tasks)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_parallel_runs_handlers_in_subshells_at_any_concurrency(tmp_path: Path) -> None:
    tasks = tmp_path / "tasks.txt"
    tasks.write_bytes(b"1\n2\n3\n")
    for parallel in (1, 3):
        result = _bash(
            LOAD
            + f'''
counter=0
my_handler() {{ counter=$((counter + 1)); return 0; }}
declare -A stats=()
dsh::process::parallel --tasks "$DSH_TEST_TASKS" --handler my_handler \
  --max-parallel {parallel} --into stats || exit 10
[[ "$counter" -eq 0 ]] || {{ echo "handler mutated caller at {parallel}" >&2; exit 11; }}
[[ "${{stats[ok]}}" == 3 ]] || exit 12
echo ok
''',
            {"DSH_TEST_TASKS": _posix_path(tasks)},
        )
        assert result.returncode == 0, result.stderr
        assert result.stdout.strip() == "ok"


def test_parallel_max_failures_stops_early(tmp_path: Path) -> None:
    tasks = tmp_path / "tasks.txt"
    tasks.write_bytes(b"1\n2\n3\n4\n5\n")
    result = _bash(
        LOAD
        + r'''
my_handler() { return 1; }
declare -A stats=()
dsh::process::parallel --tasks "$DSH_TEST_TASKS" --handler my_handler \
  --max-parallel 1 --max-failures 2 --into stats >/dev/null 2>&1
rc=$?
[[ "$rc" -eq 1 ]] || exit 10
[[ "${stats[total]}" -eq 2 ]] || { echo "total=${stats[total]}" >&2; exit 11; }
echo ok
''',
        {"DSH_TEST_TASKS": _posix_path(tasks)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_run_timeout_passes_argv_and_propagates_status(tmp_path: Path) -> None:
    log = tmp_path / "timeout.log"
    result = _bash(
        TIMEOUT_STUB
        + LOAD
        + r'''
dsh::process::run_timeout 5 --kill-after 7 -- printf '%s\n' hi
[[ $? -eq 0 ]] || exit 10
echo ok
''',
        {
            "DSH_TEST_TIMEOUT_LOG": _posix_path(log),
            "DARWIN_SH_TOOL_TIMEOUT": "_dsh_stub_timeout",
        },
    )
    assert result.returncode == 0, result.stderr
    assert log.read_text(encoding="utf-8").strip() == "--kill-after=7 5 printf %s\\n hi"

    timeout_log = tmp_path / "expired.log"
    expired = _bash(
        TIMEOUT_STUB
        + LOAD
        + r'''
dsh::process::run_timeout 1 -- true >/dev/null 2>&1
[[ $? -eq 124 ]] || exit 10
echo ok
''',
        {
            "DSH_TEST_TIMEOUT_LOG": _posix_path(timeout_log),
            "DARWIN_SH_TOOL_TIMEOUT": "_dsh_stub_timeout",
            "DSH_TEST_TIMEOUT_RC": "124",
        },
    )
    assert expired.returncode == 0, expired.stderr


def test_run_timeout_with_real_binary_does_not_pass_separator() -> None:
    # Some coreutils builds treat a trailing -- as the command itself.
    result = _bash(
        LOAD
        + r'''
if command -v timeout >/dev/null 2>&1; then
  out="$(dsh::process::run_timeout 1 -- printf 'ok\n')"
  [[ "$out" == ok ]] || exit 10
fi
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_run_timeout_strict_failure_and_best_effort(tmp_path: Path) -> None:
    # Empty PATH hides the real timeout; bash builtins and functions still work.
    strict = _bash(
        LOAD
        + r'''
dsh::process::run_timeout 1 -- true >/dev/null 2>&1
[[ $? -eq 3 ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
echo ok
''',
        {"PATH": "/nonexistent"},
    )
    assert strict.returncode == 0, strict.stderr

    relaxed = _bash(
        LOAD
        + r'''
export DARWIN_SH_PROCESS_BEST_EFFORT=1
dsh::process::run_timeout 1 -- true >/dev/null 2>&1
[[ $? -eq 0 ]] || exit 10
echo ok
''',
        {"PATH": "/nonexistent"},
    )
    assert relaxed.returncode == 0, relaxed.stderr


def test_spawn_alive_and_stop(tmp_path: Path) -> None:
    result = _bash(
        LOAD
        + r'''
dsh::process::spawn --pid-into pid -- sleep 30 || exit 10
[[ "$pid" =~ ^[0-9]+$ ]] || exit 11
dsh::process::alive "$pid" || { echo "not alive" >&2; exit 12; }
dsh::process::stop "$pid" --grace 1 --kill-after 1 || exit 13
if dsh::process::alive "$pid"; then echo "still alive" >&2; exit 14; fi
[[ -z "$(trap -p)" ]] || exit 15
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_validation_and_chinese_help(tmp_path: Path) -> None:
    result = _bash(
        LOAD
        + r'''
check() { "$@" >/dev/null 2>&1; [[ $? -eq 2 ]]; }
check dsh::process::parallel --tasks /no/such/file --handler true || exit 10
check dsh::process::parallel --tasks /etc/hosts --handler no_such_fn || exit 11
check dsh::process::parallel --tasks /etc/hosts --handler true --max-parallel 0 || exit 12
check dsh::process::parallel --tasks /etc/hosts --handler true --into IFS || exit 13
check dsh::process::parallel --bogus || exit 14
check dsh::process::run_timeout abc -- true || exit 15
check dsh::process::run_timeout 1 true || exit 16
check dsh::process::spawn --pid-into IFS -- true || exit 17
check dsh::process::alive || exit 18
check dsh::process::alive abc || exit 19
check dsh::process::stop || exit 20
check dsh::process::stop 123 --grace abc || exit 21
echo ok
'''
    )
    assert result.returncode == 0, result.stderr

    zh = _bash(
        LOAD
        + r'''
out="$(dsh::process::run_timeout --help)"
[[ "$out" == *"用法"* ]] || exit 10
echo ok
''',
        {"DARWIN_SH_LANG": "zh"},
    )
    assert zh.returncode == 0, zh.stderr
    assert zh.stdout.strip() == "ok"
