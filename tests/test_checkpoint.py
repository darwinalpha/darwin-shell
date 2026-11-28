"""Contract tests for checkpoint.sh.

Four states are distinguished by file prefixes. The module is content-agnostic:
it stores and returns marker text verbatim and never interprets JSON fields.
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


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use checkpoint || exit 91'


def _configure(root: Path, layout: str = "<stage>/<source>/<type>/<date>/<file>.json") -> str:
    return (
        f'dsh::checkpoint::configure --root "{_posix_path(root)}" '
        f'--layout "{layout}" || exit 92'
    )


def test_help_and_no_source_side_effects(tmp_path: Path) -> None:
    result = _bash(
        'before="$-"\n' + LOAD + r'''
after="$-"
[[ "$before" == "$after" ]] || exit 10
[[ -z "$(trap -p)" ]] || exit 11
for fn in configure path state mark read clear; do
  dsh::checkpoint::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 12; }
done
echo ok
''',
        {"DSH_TEST_ROOT": _posix_path(tmp_path / "unused")},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"
    assert not (tmp_path / "unused").exists()


def test_path_expansion_and_empty_segment_collapse(tmp_path: Path) -> None:
    root = tmp_path / "cp"
    result = _bash(
        LOAD + "\n" + _configure(root) + r'''
p="$(dsh::checkpoint::path stage=fetch source=stock type=daily date=20260101 file=abc)"
expected="$DSH_TEST_ROOT/fetch/stock/daily/20260101/abc.json"
[[ "$p" == "$expected" ]] || { echo "got=$p" >&2; exit 10; }
p2="$(dsh::checkpoint::path stage=fetch source= type=daily date=20260101 file=abc)"
expected2="$DSH_TEST_ROOT/fetch/daily/20260101/abc.json"
[[ "$p2" == "$expected2" ]] || { echo "got2=$p2" >&2; exit 11; }
echo ok
''',
        {"DSH_TEST_ROOT": _posix_path(root)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_path_requires_all_slots_and_rejects_bad_input(tmp_path: Path) -> None:
    root = tmp_path / "cp"
    result = _bash(
        LOAD + "\n" + _configure(root) + r'''
dsh::checkpoint::path stage=fetch >/dev/null 2>&1
[[ "$?" -eq 2 ]] || exit 10
dsh::checkpoint::path "bad value" >/dev/null 2>&1
[[ "$?" -eq 2 ]] || exit 11
dsh::checkpoint::path stage=../escape source=s type=t date=d file=f >/dev/null 2>&1
[[ "$?" -eq 0 ]] || exit 12
echo ok
''',
        {"DSH_TEST_ROOT": _posix_path(root)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_four_states_are_mutually_exclusive(tmp_path: Path) -> None:
    root = tmp_path / "cp"
    result = _bash(
        LOAD + "\n" + _configure(root) + r'''
p="$(dsh::checkpoint::path stage=fetch source=s type=t date=d file=unit)"
for state in done empty fail skip; do
  dsh::checkpoint::mark "$p" "$state" --json "{\"state\":\"$state\"}" || exit 10
  [[ "$(dsh::checkpoint::state "$p")" == "$state" ]] || { echo "state=$state" >&2; exit 11; }
  [[ "$(dsh::checkpoint::read "$p")" == "{\"state\":\"$state\"}" ]] || exit 12
  files="$(find "$(dirname "$p")" -type f -printf '%f\n' | sort | tr '\n' ' ')"
  case "$state" in
    done)  [[ "$files" == 'unit.json ' ]] || { echo "files=$files" >&2; exit 13; } ;;
    empty) [[ "$files" == 'empty.unit.json ' ]] || exit 13 ;;
    fail)  [[ "$files" == 'fail.unit.json ' ]] || exit 13 ;;
    skip)  [[ "$files" == 'skip.unit.json ' ]] || exit 13 ;;
  esac
done
echo ok
''',
        {"DSH_TEST_ROOT": _posix_path(root)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_read_is_content_agnostic(tmp_path: Path) -> None:
    root = tmp_path / "cp"
    payload = '{"retry_count":7,"note":"not interpreted"}'
    result = _bash(
        LOAD + "\n" + _configure(root) + r'''
p="$(dsh::checkpoint::path stage=s source=x type=t date=d file=u)"
dsh::checkpoint::mark "$p" fail --json "$DSH_TEST_PAYLOAD" || exit 10
[[ "$(dsh::checkpoint::read "$p")" == "$DSH_TEST_PAYLOAD" ]] || exit 11
[[ "$(dsh::checkpoint::read "$p" --state fail)" == "$DSH_TEST_PAYLOAD" ]] || exit 12
echo ok
''',
        {
            "DSH_TEST_ROOT": _posix_path(root),
            "DSH_TEST_PAYLOAD": payload,
        },
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_clear_all_or_one_state(tmp_path: Path) -> None:
    root = tmp_path / "cp"
    result = _bash(
        LOAD + "\n" + _configure(root) + r'''
p="$(dsh::checkpoint::path stage=s source=x type=t date=d file=u)"
dsh::checkpoint::mark "$p" done || exit 10
dsh::checkpoint::clear "$p" || exit 11
[[ "$(dsh::checkpoint::state "$p")" == none ]] || exit 12
dsh::checkpoint::mark "$p" fail || exit 13
mkdir -p "$(dirname "$p")"
printf '{}\n' > "$(dirname "$p")/skip.u.json"
dsh::checkpoint::clear "$p" --state skip || exit 14
[[ "$(dsh::checkpoint::state "$p")" == fail ]] || exit 15
dsh::checkpoint::clear "$p" || exit 16
[[ "$(dsh::checkpoint::state "$p")" == none ]] || exit 17
echo ok
''',
        {"DSH_TEST_ROOT": _posix_path(root)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_custom_prefixes_and_layout(tmp_path: Path) -> None:
    root = tmp_path / "cp"
    result = _bash(
        LOAD + r'''
dsh::checkpoint::configure --root "$DSH_TEST_ROOT" \
  --layout "<year>/<key>.json" --empty-prefix "e_" \
  --fail-prefix "f_" --skip-prefix "s_" || exit 90
p="$(dsh::checkpoint::path year=2026 key=item)"
[[ "$p" == "$DSH_TEST_ROOT/2026/item.json" ]] || exit 10
dsh::checkpoint::mark "$p" empty || exit 11
[[ "$(dsh::checkpoint::state "$p")" == empty ]] || exit 12
[[ -f "$DSH_TEST_ROOT/2026/e_item.json" ]] || exit 13
echo ok
''',
        {"DSH_TEST_ROOT": _posix_path(root)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_usage_errors(tmp_path: Path) -> None:
    root = tmp_path / "cp"
    cases = [
        r'dsh::checkpoint::configure --layout "<x>"',
        r'dsh::checkpoint::configure --root x --layout "plain-no-placeholder"',
        r'dsh::checkpoint::configure --root x --layout "<x>" --fail-prefix a/b',
        r'dsh::checkpoint::path stage=x',
        r'dsh::checkpoint::state',
        r'dsh::checkpoint::mark /tmp/x bogus',
        r'dsh::checkpoint::read /tmp/x --state bad',
        r'dsh::checkpoint::clear /tmp/x --state bad',
    ]
    for script in cases:
        result = _bash(
            LOAD + "\n" + script + "\n" + r'[[ "$?" -eq 2 ]] || exit 10; echo ok',
            {"DSH_TEST_ROOT": _posix_path(root)},
        )
        assert result.returncode == 0, (script, result.stderr)
        assert result.stdout.strip() == "ok", script


def test_chinese_help_renders() -> None:
    result = _bash(
        LOAD + "\ndsh::checkpoint::mark --help",
        {"DARWIN_SH_LANG": "zh"},
    )
    assert result.returncode == 0, result.stderr
    assert "原子发布" in result.stdout
