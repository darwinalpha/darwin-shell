"""Contract tests for lock.sh.

The host is Git Bash/Cygwin without flock, so a shell-function stub is
injected through DARWIN_SH_TOOL_FLOCK. Tests verify lock.sh's own contract:
argv passed to flock, exit-code mapping, fd lifecycle and degraded modes.
The flock syscall semantics themselves belong to the system utility.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import time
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
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", script],
        capture_output=True,
        text=True,
        env=env,
        check=False,
    )


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use lock || exit 91'

STUB = r'''
_dsh_stub_flock() {
  printf '%s\n' "$*" >> "$DSH_TEST_FLOCK_LOG"
  return "${DSH_TEST_FLOCK_RC:-0}"
}
DARWIN_SH_TOOL_FLOCK=_dsh_stub_flock
'''


def _stub_env(log: Path, root: Path, rc: int = 0) -> dict[str, str]:
    return {
        "DSH_TEST_FLOCK_LOG": _posix_path(log),
        "DSH_TEST_DIR": _posix_path(root),
        "DSH_TEST_FLOCK_RC": str(rc),
        "DARWIN_SH_TOOL_FLOCK": "_dsh_stub_flock",
    }


def test_help_and_no_source_side_effects() -> None:
    result = _bash(
        'before="$-"\nunset LOCK_DIR\n'
        + LOAD
        + r'''
after="$-"
[[ "$before" == "$after" ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
[[ -z "${LOCK_DIR+x}" ]] || exit 12
for fn in acquire release with_lock prune_stale; do
  dsh::lock::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 13; }
done
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_acquire_passes_fd_and_release_keeps_lock_file(tmp_path: Path) -> None:
    log = tmp_path / "flock.log"
    result = _bash(
        STUB
        + LOAD
        + r'''
dir="$DSH_TEST_DIR/locks"
dsh::lock::acquire job1 --dir "$dir" --into fd || exit 10
[[ -n "$fd" ]] || exit 11
( true >&"$fd" ) 2>/dev/null || { echo "fd closed after acquire" >&2; exit 12; }
[[ -f "$dir/job1.lock" ]] || exit 13
dsh::lock::release "$fd" || exit 14
if ( true >&"$fd" ) 2>/dev/null; then echo "fd still open" >&2; exit 15; fi
[[ -f "$dir/job1.lock" ]] || { echo "release removed the lock file" >&2; exit 16; }
[[ ${#_dsh_private_lock_fds[@]} -eq 0 ]] || exit 17
echo ok
''',
        _stub_env(log, tmp_path),
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    parts = log.read_text(encoding="utf-8").strip().split()
    assert parts[0] == "-n"
    assert parts[1].isdigit()


def test_acquire_busy_timeout_and_flock_error(tmp_path: Path) -> None:
    busy_log = tmp_path / "busy.log"
    busy = _bash(
        STUB
        + LOAD
        + r'''
dsh::lock::acquire job --dir "$DSH_TEST_DIR/locks" >/dev/null 2>&1
[[ $? -eq 7 ]] || exit 10
[[ ${#_dsh_private_lock_fds[@]} -eq 0 ]] || exit 11
echo ok
''',
        _stub_env(busy_log, tmp_path, rc=1),
    )
    assert busy.returncode == 0, busy.stderr

    timeout_log = tmp_path / "timeout.log"
    timeout = _bash(
        STUB
        + LOAD
        + r'''
dsh::lock::acquire job --dir "$DSH_TEST_DIR/locks" --timeout 5 >/dev/null 2>&1
[[ $? -eq 124 ]] || exit 10
echo ok
''',
        _stub_env(timeout_log, tmp_path, rc=1),
    )
    assert timeout.returncode == 0, timeout.stderr
    assert "-w 5" in timeout_log.read_text(encoding="utf-8")

    error_log = tmp_path / "error.log"
    error = _bash(
        STUB
        + LOAD
        + r'''
dsh::lock::acquire job --dir "$DSH_TEST_DIR/locks" >/dev/null 2>&1
[[ $? -eq 3 ]] || exit 10
echo ok
''',
        _stub_env(error_log, tmp_path, rc=9),
    )
    assert error.returncode == 0, error.stderr


def test_flock_missing_is_strict_by_default(tmp_path: Path) -> None:
    result = _bash(
        LOAD
        + r'''
unset DARWIN_SH_TOOL_FLOCK
dsh::lock::acquire job --dir "$DSH_TEST_DIR/locks" >/dev/null 2>&1
[[ $? -eq 3 ]] || exit 10
echo ok
''',
        {"DSH_TEST_DIR": _posix_path(tmp_path)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_best_effort_degrades_without_flock_or_writable_dir(tmp_path: Path) -> None:
    no_flock = _bash(
        LOAD
        + r'''
unset DARWIN_SH_TOOL_FLOCK
export DARWIN_SH_LOCK_BEST_EFFORT=1
dsh::lock::acquire job --dir "$DSH_TEST_DIR/locks" >/dev/null 2>&1
[[ $? -eq 0 ]] || exit 10
echo ok
''',
        {"DSH_TEST_DIR": _posix_path(tmp_path)},
    )
    assert no_flock.returncode == 0, no_flock.stderr

    (tmp_path / "afile").write_bytes(b"not a directory")
    bad_dir = _bash(
        STUB
        + LOAD
        + r'''
export DARWIN_SH_LOCK_BEST_EFFORT=1
dsh::lock::acquire job --dir "$DSH_TEST_DIR/afile" >/dev/null 2>&1
[[ $? -eq 0 ]] || exit 10
echo ok
''',
        _stub_env(tmp_path / "stub.log", tmp_path),
    )
    assert bad_dir.returncode == 0, bad_dir.stderr
    assert bad_dir.stdout.strip() == "ok"


def test_name_and_option_validation(tmp_path: Path) -> None:
    result = _bash(
        LOAD
        + r'''
check() { "$@" >/dev/null 2>&1; [[ $? -eq 2 ]]; }
check dsh::lock::acquire || exit 10
check dsh::lock::acquire ../evil || exit 11
check dsh::lock::acquire a/b || exit 12
check dsh::lock::acquire job --timeout -1 || exit 13
check dsh::lock::acquire job --into IFS || exit 14
check dsh::lock::acquire job --bogus || exit 15
check dsh::lock::release || exit 16
check dsh::lock::release abc || exit 17
check dsh::lock::with_lock || exit 18
check dsh::lock::with_lock job --into x || exit 19
check dsh::lock::with_lock job -- || exit 20
check dsh::lock::prune_stale --bogus || exit 21
echo ok
''',
        {"DSH_TEST_DIR": _posix_path(tmp_path)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_with_lock_runs_command_propagates_status_and_releases(tmp_path: Path) -> None:
    log = tmp_path / "flock.log"
    result = _bash(
        STUB
        + LOAD
        + r'''
out="$(dsh::lock::with_lock job --dir "$DSH_TEST_DIR/locks" -- bash -c 'echo ran; exit 42')"
rc=$?
[[ "$out" == "ran" ]] || exit 10
[[ "$rc" -eq 42 ]] || exit 11
[[ ${#_dsh_private_lock_fds[@]} -eq 0 ]] || exit 12
echo ok
''',
        _stub_env(log, tmp_path),
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"

    busy_log = tmp_path / "busy.log"
    busy = _bash(
        STUB
        + LOAD
        + r'''
out="$(dsh::lock::with_lock job --dir "$DSH_TEST_DIR/locks" -- echo SHOULD_NOT_RUN 2>/dev/null)"
rc=$?
[[ "$rc" -eq 7 ]] || exit 10
[[ -z "$out" ]] || exit 11
echo ok
''',
        _stub_env(busy_log, tmp_path, rc=1),
    )
    assert busy.returncode == 0, busy.stderr


def test_release_all_closes_every_fd(tmp_path: Path) -> None:
    log = tmp_path / "flock.log"
    result = _bash(
        STUB
        + LOAD
        + r'''
dir="$DSH_TEST_DIR/locks"
dsh::lock::acquire one --dir "$dir" --into fd1 || exit 10
dsh::lock::acquire two --dir "$dir" --into fd2 || exit 11
[[ "$fd1" != "$fd2" ]] || exit 12
dsh::lock::release --all || exit 13
if ( true >&"$fd1" ) 2>/dev/null; then exit 14; fi
if ( true >&"$fd2" ) 2>/dev/null; then exit 15; fi
[[ ${#_dsh_private_lock_fds[@]} -eq 0 ]] || exit 16
echo ok
''',
        _stub_env(log, tmp_path),
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def _seed_locks(root: Path) -> tuple[Path, Path]:
    locks = root / "locks"
    locks.mkdir(exist_ok=True)
    old = locks / "old.lock"
    new = locks / "new.lock"
    old.write_bytes(b"")
    new.write_bytes(b"")
    stamp = time.time() - 10 * 86400
    os.utime(old, (stamp, stamp))
    return old, new


def test_prune_stale_probes_flock_before_removal(tmp_path: Path) -> None:
    old, new = _seed_locks(tmp_path)
    log = tmp_path / "probe.log"
    result = _bash(
        STUB
        + LOAD
        + r'''
n="$(dsh::lock::prune_stale 7 --dir "$DSH_TEST_DIR/locks")"
[[ "$n" == 1 ]] || exit 10
echo ok
''',
        _stub_env(log, tmp_path),
    )
    assert result.returncode == 0, result.stderr
    assert not old.exists()
    assert new.exists()
    probe = log.read_text(encoding="utf-8")
    assert "-n" in probe
    assert "old.lock" in probe
    assert " true" in probe


def test_prune_stale_keeps_held_locks_and_supports_dry_run(tmp_path: Path) -> None:
    old, _ = _seed_locks(tmp_path)
    held_log = tmp_path / "held.log"
    held = _bash(
        STUB
        + LOAD
        + r'''
n="$(dsh::lock::prune_stale 7 --dir "$DSH_TEST_DIR/locks")"
[[ "$n" == 0 ]] || exit 10
echo ok
''',
        _stub_env(held_log, tmp_path, rc=1),
    )
    assert held.returncode == 0, held.stderr
    assert old.exists()

    dry_log = tmp_path / "dry.log"
    dry = _bash(
        STUB
        + LOAD
        + r'''
out="$(dsh::lock::prune_stale 7 --dir "$DSH_TEST_DIR/locks" --dry-run)"
[[ "$out" == *"old.lock"* ]] || exit 10
echo ok
''',
        _stub_env(dry_log, tmp_path),
    )
    assert dry.returncode == 0, dry.stderr
    assert old.exists()
    assert not dry_log.exists()


def test_chinese_help_is_translated(tmp_path: Path) -> None:
    result = _bash(
        LOAD
        + r'''
out="$(dsh::lock::acquire --help)"
[[ "$out" == *"用法"* ]] || exit 10
echo ok
''',
        {"DARWIN_SH_LANG": "zh", "DSH_TEST_DIR": _posix_path(tmp_path)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
