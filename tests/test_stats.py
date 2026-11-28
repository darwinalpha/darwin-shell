"""Contract tests for stats.sh.

Counters, lists and messages are generic data: no rc semantics, manifest
reads, traps or notification assembly. Cross-process aggregation uses NUL
records so arbitrary text survives intact.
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


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use stats || exit 91'

JQ_STUB = r'''
_stub_jq() {
  if [[ "$1" == "-n" ]]; then
    printf '%s\n' '{"counters":{"success":9},"stage":"s"}'
    return 0
  fi
  if [[ "$1" == "-Rs" ]]; then
    printf '%s\n' '[]'
    return 0
  fi
  return 1
}
DARWIN_SH_TOOL_JQ=_stub_jq
'''


def test_help_and_no_source_side_effects() -> None:
    result = _bash(
        'before="$-"\n' + LOAD + r'''
after="$-"
[[ "$before" == "$after" ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
for fn in init record add list message get result flush merge dump_json; do
  dsh::stats::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 12; }
done
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_record_add_get_and_custom_dims() -> None:
    result = _bash(
        LOAD + r'''
dsh::stats::init --dims "jobs,errors" || exit 10
dsh::stats::record jobs || exit 11
dsh::stats::record jobs 3 || exit 12
dsh::stats::add errors 2 || exit 13
[[ "$(dsh::stats::get jobs)" == 4 ]] || exit 14
[[ "$(dsh::stats::get errors)" == 2 ]] || exit 15
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_result_returns_flat_assoc_array() -> None:
    result = _bash(
        LOAD + r'''
dsh::stats::init --dims "success,fail" || exit 10
dsh::stats::record success 2
dsh::stats::list failed "a b" "c\d"
dsh::stats::message error "bad"
declare -A R=()
dsh::stats::result --into R || exit 11
[[ "${R[counter.success]}" == 2 ]] || exit 12
[[ "${R[counter.fail]}" == 0 ]] || exit 13
[[ "${R[list.failed.count]}" == 2 ]] || exit 14
[[ "${R[list.failed.0]}" == "a b" ]] || exit 15
[[ "${R[list.failed.1]}" == 'c\d' ]] || exit 16
[[ "${R[msg.error.0]}" == bad ]] || exit 17
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_flush_merge_preserves_arbitrary_text(tmp_path: Path) -> None:
    work = tmp_path / "stats"
    result = _bash(
        LOAD + r'''
dsh::stats::init --dims "success,fail" || exit 10
dsh::stats::record success 3
dsh::stats::record fail 1
dsh::stats::list failed "line1
line2" 'back\slash'
dsh::stats::message warn "careful: a=b"
dsh::stats::flush "$DSH_TEST_WORK" || exit 11
dsh::stats::init --dims "success,fail" || exit 12
dsh::stats::record success 1
dsh::stats::merge "$DSH_TEST_WORK" || exit 13
[[ "$(dsh::stats::get success)" == 4 ]] || exit 14
[[ "$(dsh::stats::get fail)" == 1 ]] || exit 15
declare -A R=()
dsh::stats::result --into R || exit 16
[[ "${R[list.failed.count]}" == 2 ]] || exit 17
[[ "${R[list.failed.0]}" == $'line1\nline2' ]] || exit 18
[[ "${R[list.failed.1]}" == 'back\slash' ]] || exit 19
[[ "${R[msg.warn.0]}" == "careful: a=b" ]] || exit 20
echo ok
''',
        {"DSH_TEST_WORK": _posix_path(work)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    assert list(work.glob("*.stats")) == []


def test_merge_concurrent_files(tmp_path: Path) -> None:
    work = tmp_path / "stats"
    result = _bash(
        LOAD + r'''
dsh::stats::init --dims "n" || exit 10
dsh::stats::record n 2
dsh::stats::flush "$DSH_TEST_WORK" || exit 11
printf 'cnt\0n\0%s\0' 5 > "$DSH_TEST_WORK/other.stats"
dsh::stats::init --dims "n" || exit 12
dsh::stats::merge "$DSH_TEST_WORK" || exit 13
[[ "$(dsh::stats::get n)" == 7 ]] || exit 14
echo ok
''',
        {"DSH_TEST_WORK": _posix_path(work)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_dump_json_uses_jq_and_writes_atomically(tmp_path: Path) -> None:
    target = tmp_path / "out.json"
    result = _bash(
        JQ_STUB + "\n" + LOAD + r'''
dsh::stats::init --dims "success" || exit 10
dsh::stats::record success 9
dsh::stats::dump_json "$DSH_TEST_TARGET" --started 100 --finished 160 \
  --exit-code 0 --stage s || exit 11
[[ "$(cat "$DSH_TEST_TARGET")" == '{"counters":{"success":9},"stage":"s"}' ]] || exit 12
echo ok
''',
        {"DSH_TEST_TARGET": _posix_path(target)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    assert not list(tmp_path.glob(".*.tmp.*"))


def test_dump_json_missing_jq_is_hard_error(tmp_path: Path) -> None:
    result = _bash(
        LOAD + r'''
dsh::stats::init || exit 10
DARWIN_SH_TOOL_JQ=__nonexistent_jq__ \
  dsh::stats::dump_json "$DSH_TEST_TARGET" 2>/dev/null
[[ "$?" -eq 3 ]] || exit 11
[[ ! -e "$DSH_TEST_TARGET" ]] || exit 12
echo ok
''',
        {"DSH_TEST_TARGET": _posix_path(tmp_path / "out.json")},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_usage_errors() -> None:
    cases = [
        r'dsh::stats::init --dims "bad-name"',
        r'dsh::stats::init --dims ""',
        r'dsh::stats::record bad-name',
        r'dsh::stats::record n xyz',
        r'dsh::stats::add n',
        r'dsh::stats::list',
        r'dsh::stats::message error',
        r'dsh::stats::get',
        r'dsh::stats::result',
        r'dsh::stats::result --into _dsh_private_stats_x',
        r'dsh::stats::flush',
        r'dsh::stats::merge',
        r'dsh::stats::dump_json /tmp/x --started abc',
        r'dsh::stats::dump_json /tmp/x --bogus 1',
    ]
    for script in cases:
        result = _bash(
            LOAD + "\n" + script + "\n" + r'[[ "$?" -eq 2 ]] || exit 10; echo ok'
        )
        assert result.returncode == 0, (script, result.stderr)
        assert result.stdout.strip() == "ok", script


def test_chinese_help_renders() -> None:
    result = _bash(
        LOAD + "\ndsh::stats::record --help",
        {"DARWIN_SH_LANG": "zh"},
    )
    assert result.returncode == 0, result.stderr
    assert "不解释退出码" in result.stdout
