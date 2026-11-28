"""Contract tests for sched.sh.

Tests run in fresh bash processes with sandbox directories. Modes are checked
against observable side effects (handler call order, stats, limits) rather
than internal state.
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


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use sched || exit 91'


def _write(path: Path, lines: list[str]) -> str:
    path.write_bytes(("\n".join(lines) + "\n").encode("utf-8"))
    return _posix_path(path)


def test_help_and_no_source_side_effects() -> None:
    result = _bash(
        'before="$-"\n' + LOAD + r'''
after="$-"
[[ "$before" == "$after" ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
dsh::sched::run --help >/dev/null || exit 12
echo ok
'''
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_flat_delegates_stats_to_process(tmp_path: Path) -> None:
    items = _write(tmp_path / "items.txt", ["a", "b", "c"])
    result = _bash(
        LOAD
        + r'''
flat_h() { case "$2" in b) return 5 ;; c) return 1 ;; esac; return 0; }
declare -A stats=()
dsh::sched::run --mode flat --items "$DSH_TEST_ITEMS" --handler flat_h \
  --skip-codes 5 --into stats
[[ "$?" -eq 1 ]] || exit 10
[[ "${stats[total]}" == 3 && "${stats[ok]}" == 1 ]] || exit 11
[[ "${stats[skip]}" == 1 && "${stats[fail]}" == 1 ]] || exit 12
echo ok
''',
        {"DSH_TEST_ITEMS": items},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_grouped_runs_group_handler_concurrently(tmp_path: Path) -> None:
    groups = _write(tmp_path / "groups.txt", ["g1", "g2", "g3"])
    seen = tmp_path / "seen.txt"
    result = _bash(
        LOAD
        + r'''
grp_h() { echo "$1" >> "$DSH_TEST_SEEN"; return 0; }
declare -A stats=()
dsh::sched::run --mode grouped --groups "$DSH_TEST_GROUPS" --handler grp_h \
  --max-parallel 2 --into stats
[[ "$?" -eq 0 ]] || exit 10
[[ "${stats[total]}" == 3 && "${stats[ok]}" == 3 ]] || exit 11
echo ok
''',
        {"DSH_TEST_GROUPS": groups, "DSH_TEST_SEEN": _posix_path(seen)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    assert sorted(seen.read_text(encoding="utf-8").split()) == ["g1", "g2", "g3"]


def test_grouped_calls_hooks_around_group_handler(tmp_path: Path) -> None:
    groups = _write(tmp_path / "groups.txt", ["g1"])
    seen = tmp_path / "seen.txt"
    result = _bash(
        LOAD
        + r'''
grp_h() { echo "handler:$1" >> "$DSH_TEST_SEEN"; return 0; }
start_h() { echo "start:$1" >> "$DSH_TEST_SEEN"; }
end_h() { echo "end:$1" >> "$DSH_TEST_SEEN"; }
dsh::sched::run --mode grouped --groups "$DSH_TEST_GROUPS" --handler grp_h \
  --on-group-start start_h --on-group-end end_h >/dev/null
[[ "$?" -eq 0 ]] || exit 10
echo ok
''',
        {"DSH_TEST_GROUPS": groups, "DSH_TEST_SEEN": _posix_path(seen)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    assert seen.read_text(encoding="utf-8").splitlines() == [
        "start:g1",
        "handler:g1",
        "end:g1",
    ]


def test_nested_runs_cross_product_with_provider(tmp_path: Path) -> None:
    outers = _write(tmp_path / "outers.txt", ["o1", "o2"])
    middles = _write(tmp_path / "middles.txt", ["m1", "m2"])
    seen = tmp_path / "seen.txt"
    result = _bash(
        LOAD
        + r'''
provider() { printf 'x\ny\n'; }
nest_h() { echo "$1|$2|$3" >> "$DSH_TEST_SEEN"; return 0; }
declare -A stats=()
dsh::sched::run --mode nested --outers "$DSH_TEST_OUTERS" \
  --middles "$DSH_TEST_MIDDLES" --inner-provider provider --handler nest_h \
  --into stats
[[ "$?" -eq 0 ]] || exit 10
[[ "${stats[total]}" == 8 && "${stats[ok]}" == 8 ]] || exit 11
echo ok
''',
        {
            "DSH_TEST_OUTERS": outers,
            "DSH_TEST_MIDDLES": middles,
            "DSH_TEST_SEEN": _posix_path(seen),
        },
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    assert seen.read_text(encoding="utf-8").splitlines() == [
        "o1|m1|x",
        "o1|m1|y",
        "o1|m2|x",
        "o1|m2|y",
        "o2|m1|x",
        "o2|m1|y",
        "o2|m2|x",
        "o2|m2|y",
    ]


def test_nested_honours_layered_limits(tmp_path: Path) -> None:
    outers = _write(tmp_path / "outers.txt", ["o1", "o2", "o3"])
    middles = _write(tmp_path / "middles.txt", ["m1", "m2", "m3"])
    inners = _write(tmp_path / "inners.txt", ["i1", "i2", "i3"])
    seen = tmp_path / "seen.txt"
    result = _bash(
        LOAD
        + r'''
nest_h() { echo "$1|$2|$3" >> "$DSH_TEST_SEEN"; return 0; }
declare -A stats=()
dsh::sched::run --mode nested --outers "$DSH_TEST_OUTERS" \
  --middles "$DSH_TEST_MIDDLES" --items "$DSH_TEST_INNERS" --handler nest_h \
  --limit-outer 2 --limit-middle 2 --limit-inner 1 --into stats
[[ "$?" -eq 0 ]] || exit 10
[[ "${stats[total]}" == 4 && "${stats[ok]}" == 4 ]] || exit 11
echo ok
''',
        {
            "DSH_TEST_OUTERS": outers,
            "DSH_TEST_MIDDLES": middles,
            "DSH_TEST_INNERS": inners,
            "DSH_TEST_SEEN": _posix_path(seen),
        },
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    assert seen.read_text(encoding="utf-8").splitlines() == [
        "o1|m1|i1",
        "o1|m2|i1",
        "o2|m1|i1",
        "o2|m2|i1",
    ]


def test_nested_circuit_break_is_scoped_to_middle(tmp_path: Path) -> None:
    outers = _write(tmp_path / "outers.txt", ["o1"])
    middles = _write(tmp_path / "middles.txt", ["m1", "m2"])
    inners = _write(tmp_path / "inners.txt", ["i1", "i2", "i3"])
    seen = tmp_path / "seen.txt"
    result = _bash(
        LOAD
        + r'''
nest_h() {
  echo "$1|$2|$3" >> "$DSH_TEST_SEEN"
  [[ "$3" == i1 ]] && return 1
  return 0
}
declare -A stats=()
dsh::sched::run --mode nested --outers "$DSH_TEST_OUTERS" \
  --middles "$DSH_TEST_MIDDLES" --items "$DSH_TEST_INNERS" --handler nest_h \
  --max-failures 1 --into stats
[[ "$?" -eq 1 ]] || exit 10
[[ "${stats[total]}" == 2 && "${stats[ok]}" == 0 && "${stats[fail]}" == 2 ]] || exit 11
echo ok
''',
        {
            "DSH_TEST_OUTERS": outers,
            "DSH_TEST_MIDDLES": middles,
            "DSH_TEST_INNERS": inners,
            "DSH_TEST_SEEN": _posix_path(seen),
        },
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    # One failed item per middle; remaining inners in each middle are skipped.
    assert seen.read_text(encoding="utf-8").splitlines() == ["o1|m1|i1", "o1|m2|i1"]


def test_nested_skip_codes_classify_without_failing(tmp_path: Path) -> None:
    outers = _write(tmp_path / "outers.txt", ["o1"])
    middles = _write(tmp_path / "middles.txt", ["m1"])
    inners = _write(tmp_path / "inners.txt", ["i1", "i2"])
    result = _bash(
        LOAD
        + r'''
nest_h() { [[ "$3" == i1 ]] && return 5; return 0; }
declare -A stats=()
dsh::sched::run --mode nested --outers "$DSH_TEST_OUTERS" \
  --middles "$DSH_TEST_MIDDLES" --items "$DSH_TEST_INNERS" --handler nest_h \
  --skip-codes 5 --into stats
[[ "$?" -eq 0 ]] || exit 10
[[ "${stats[skip]}" == 1 && "${stats[ok]}" == 1 && "${stats[fail]}" == 0 ]] || exit 11
echo ok
''',
        {
            "DSH_TEST_OUTERS": outers,
            "DSH_TEST_MIDDLES": middles,
            "DSH_TEST_INNERS": inners,
        },
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_nested_failing_provider_skips_only_that_middle(tmp_path: Path) -> None:
    outers = _write(tmp_path / "outers.txt", ["o1"])
    middles = _write(tmp_path / "middles.txt", ["m1", "m2"])
    result = _bash(
        LOAD
        + r'''
provider() { [[ "$2" == m1 ]] && return 1; printf 'x\n'; }
nest_h() { echo "$2" >> "$DSH_TEST_SEEN"; return 0; }
dsh::sched::run --mode nested --outers "$DSH_TEST_OUTERS" \
  --middles "$DSH_TEST_MIDDLES" --inner-provider provider --handler nest_h >/dev/null
[[ "$?" -eq 0 ]] || exit 10
echo ok
''',
        {
            "DSH_TEST_OUTERS": outers,
            "DSH_TEST_MIDDLES": middles,
            "DSH_TEST_SEEN": _posix_path(tmp_path / "seen.txt"),
        },
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    assert (tmp_path / "seen.txt").read_text(encoding="utf-8").split() == ["m2"]


def test_empty_lists_produce_zero_stats(tmp_path: Path) -> None:
    outers = _write(tmp_path / "outers.txt", [])
    middles = _write(tmp_path / "middles.txt", ["m1"])
    inners = _write(tmp_path / "inners.txt", ["i1"])
    result = _bash(
        LOAD
        + r'''
nest_h() { return 0; }
declare -A stats=([total]=99)
dsh::sched::run --mode nested --outers "$DSH_TEST_OUTERS" \
  --middles "$DSH_TEST_MIDDLES" --items "$DSH_TEST_INNERS" --handler nest_h \
  --into stats
[[ "$?" -eq 0 ]] || exit 10
[[ "${stats[total]}" == 0 && "${stats[ok]}" == 0 ]] || exit 11
echo ok
''',
        {
            "DSH_TEST_OUTERS": outers,
            "DSH_TEST_MIDDLES": middles,
            "DSH_TEST_INNERS": inners,
        },
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_usage_errors(tmp_path: Path) -> None:
    items = _write(tmp_path / "items.txt", ["a"])
    cases = [
        r'dsh::sched::run --mode bogus --handler h',
        r'dsh::sched::run --mode flat --items "$DSH_TEST_ITEMS"',
        r'dsh::sched::run --mode flat --items "$DSH_TEST_ITEMS" --handler h --into _dsh_private_sched_x',
        r'dsh::sched::run --mode flat --items "$DSH_TEST_ITEMS" --handler h --max-parallel x',
        r'dsh::sched::run --mode grouped --handler h',
        r'dsh::sched::run --mode flat --items "$DSH_TEST_ITEMS" --handler h --bogus',
    ]
    for script in cases:
        result = _bash(
            LOAD + "\n" + script + "\n" + r'[[ "$?" -eq 2 ]] || exit 10; echo ok',
            {"DSH_TEST_ITEMS": items},
        )
        assert result.returncode == 0, (script, result.stderr)
        assert result.stdout.strip() == "ok", script


def test_chinese_help_renders() -> None:
    result = _bash(
        LOAD + "\ndsh::sched::run --help",
        {"DARWIN_SH_LANG": "zh"},
    )
    assert result.returncode == 0, result.stderr
    assert "用法" in result.stdout
