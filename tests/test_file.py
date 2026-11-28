"""Contract tests for file.sh.

Each case runs in a fresh bash with a sandbox directory, so no test touches
the real temporary area or the project tree.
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


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use file || exit 91'


def test_all_public_functions_support_help() -> None:
    result = _bash(
        LOAD + '''
for fn in size count is_empty atomic_write temp_dir prune_stale; do
  dsh::file::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 10; }
done
'''
    )
    assert result.returncode == 0, result.stderr


def test_load_does_not_mutate_shell_state() -> None:
    result = _bash(
        '''
before="$-"
''' + LOAD + '''
after="$-"
[[ "$before" == "$after" ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
'''
    )
    assert result.returncode == 0, result.stderr


def test_size_reports_byte_count_and_missing_is_a_status(tmp_path: Path) -> None:
    target = tmp_path / "sample.bin"
    target.write_bytes(b"abcdef")
    posix = _posix_path(target)
    result = _bash(
        LOAD + f'''
got="$(dsh::file::size "{posix}")" || exit 10
[[ "$got" == 6 ]] || {{ echo "got=$got" >&2; exit 11; }}
dsh::file::size "{posix}.missing" >/dev/null 2>&1
rc=$?
[[ "$rc" -eq 1 ]] || exit 12
echo survived
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_size_handles_empty_file_and_spaces_in_name(tmp_path: Path) -> None:
    target = tmp_path / "name with spaces.txt"
    target.write_bytes(b"")
    posix = _posix_path(target)
    result = _bash(
        LOAD + f'''
got="$(dsh::file::size "{posix}")" || exit 10
[[ "$got" == 0 ]] || {{ echo "got=$got" >&2; exit 11; }}
'''
    )
    assert result.returncode == 0, result.stderr


def test_counts_files_with_optional_pattern(tmp_path: Path) -> None:
    (tmp_path / "a.log").write_text("a")
    (tmp_path / "b.log").write_text("b")
    (tmp_path / "c.txt").write_text("c")
    nested = tmp_path / "nested"
    nested.mkdir()
    (nested / "d.log").write_text("d")
    posix = _posix_path(tmp_path)
    result = _bash(
        LOAD + f'''
all="$(dsh::file::count "{posix}")" || exit 10
[[ "$all" == 4 ]] || {{ echo "all=$all" >&2; exit 11; }}
logs="$(dsh::file::count "{posix}" "*.log")" || exit 12
[[ "$logs" == 3 ]] || {{ echo "logs=$logs" >&2; exit 13; }}
'''
    )
    assert result.returncode == 0, result.stderr


def test_count_unreadable_dir_is_usage_error_not_zero(tmp_path: Path) -> None:
    posix = _posix_path(tmp_path / "does-not-exist")
    result = _bash(
        LOAD + f'''
dsh::file::count "{posix}" >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 10
echo survived
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_is_empty_distinguishes_empty_from_nonempty(tmp_path: Path) -> None:
    empty = tmp_path / "empty"
    empty.mkdir()
    full = tmp_path / "full"
    full.mkdir()
    (full / ".hidden").write_text("x")
    result = _bash(
        LOAD + f'''
dsh::file::is_empty "{_posix_path(empty)}" || exit 10
dsh::file::is_empty "{_posix_path(full)}" 2>/dev/null
[[ $? -eq 1 ]] || exit 11
dsh::file::is_empty "{_posix_path(tmp_path / 'missing')}" >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 12
'''
    )
    assert result.returncode == 0, result.stderr


def test_atomic_write_reads_stdin_and_replaces_target(tmp_path: Path) -> None:
    target = tmp_path / "data.txt"
    target.write_text("old")
    posix = _posix_path(target)
    result = _bash(
        LOAD + f'''
printf 'line1\\nline2\\n' | dsh::file::atomic_write "{posix}" || exit 10
[[ "$(cat "{posix}")" == $'line1\\nline2' ]] || {{ echo bad-content >&2; exit 11; }}
leftovers="$(find "{_posix_path(tmp_path)}" -name '.*.tmp.*' | wc -l)"
[[ "${{leftovers// /}}" == 0 ]] || {{ echo "leftover tmp" >&2; exit 12; }}
'''
    )
    assert result.returncode == 0, result.stderr


def test_atomic_write_cleans_temp_on_failure(tmp_path: Path) -> None:
    target = tmp_path / "data.txt"
    posix = _posix_path(target)
    result = _bash(
        LOAD + f'''
mv() {{ return 1; }}
printf 'payload' | dsh::file::atomic_write "{posix}" 2>/dev/null
rc=$?
[[ "$rc" -eq 1 ]] || exit 10
[[ ! -e "{posix}" ]] || exit 11
leftovers="$(find "{_posix_path(tmp_path)}" -name '.*.tmp.*' | wc -l)"
[[ "${{leftovers// /}}" == 0 ]] || {{ echo "leftover tmp" >&2; exit 12; }}
echo survived
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_temp_dir_uses_override_and_rejects_bad_prefix(tmp_path: Path) -> None:
    root = tmp_path / "tmp-root"
    root.mkdir()
    result = _bash(
        LOAD + f'''
dir="$(dsh::file::temp_dir job)" || exit 10
[[ "$dir" == {_posix_path(root)}/job.* ]] || {{ echo "dir=$dir" >&2; exit 11; }}
[[ -d "$dir" ]] || exit 12
dsh::file::temp_dir 'bad/prefix' >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 13
''',
        extra_env={"DARWIN_SH_TMPDIR": _posix_path(root)},
    )
    assert result.returncode == 0, result.stderr


def test_prune_stale_removes_only_old_matching_entries(tmp_path: Path) -> None:
    stale = tmp_path / "stale.log"
    stale.write_text("old")
    fresh = tmp_path / "fresh.log"
    fresh.write_text("new")
    other = tmp_path / "stale.txt"
    other.write_text("old")
    old = time.time() - 20 * 86400
    os.utime(stale, (old, old))
    os.utime(other, (old, old))
    result = _bash(
        LOAD + f'''
removed="$(dsh::file::prune_stale "{_posix_path(tmp_path)}" 7 --name '*.log')" || exit 10
[[ "$removed" == 1 ]] || {{ echo "removed=$removed" >&2; exit 11; }}
[[ ! -e "{_posix_path(stale)}" ]] || exit 12
[[ -e "{_posix_path(fresh)}" ]] || exit 13
[[ -e "{_posix_path(other)}" ]] || exit 14
'''
    )
    assert result.returncode == 0, result.stderr


def test_prune_stale_dry_run_lists_without_deleting(tmp_path: Path) -> None:
    stale = tmp_path / "stale.log"
    stale.write_text("old")
    old = time.time() - 20 * 86400
    os.utime(stale, (old, old))
    result = _bash(
        LOAD + f'''
out="$(dsh::file::prune_stale "{_posix_path(tmp_path)}" 7 --dry-run)" || exit 10
[[ "$out" == *"stale.log"* ]] || {{ echo "out=$out" >&2; exit 11; }}
[[ -e "{_posix_path(stale)}" ]] || exit 12
'''
    )
    assert result.returncode == 0, result.stderr


def test_prune_stale_honours_global_dry_run_and_rejects_bad_days(tmp_path: Path) -> None:
    stale = tmp_path / "stale.log"
    stale.write_text("old")
    old = time.time() - 20 * 86400
    os.utime(stale, (old, old))
    result = _bash(
        LOAD + f'''
out="$(dsh::file::prune_stale "{_posix_path(tmp_path)}" 7)" || exit 10
[[ "$out" == *"stale.log"* ]] || {{ echo "out=$out" >&2; exit 11; }}
[[ -e "{_posix_path(stale)}" ]] || exit 12
dsh::file::prune_stale "{_posix_path(tmp_path)}" not-a-number >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 13
''',
        extra_env={"DARWIN_SH_DRY_RUN": "1"},
    )
    assert result.returncode == 0, result.stderr
