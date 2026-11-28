"""Contract tests for json.sh.

A deterministic jq stub is injected through DARWIN_SH_TOOL_JQ. The stub
records the exact argv it receives and emits canned output, so these tests
verify json.sh's argument handling, exit codes and data flow without depending
on a real jq binary or its version-specific behaviour.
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


# The stub logs argv to $JQ_STUB_LOG and emits $JQ_STUB_OUT. When
# JQ_STUB_FAIL=1 it exits 1 instead, simulating a jq parse error.
JQ_STUB = r'''
jq_stub() {
  local out="${JQ_STUB_OUT:-}" first="${1:-}"
  printf '%s\n' "$*" >> "$JQ_STUB_LOG"
  if [[ "${JQ_STUB_FAIL:-0}" == 1 ]]; then
    return 1
  fi
  if [[ "$first" == "empty" ]]; then
    return 0
  fi
  printf '%s\n' "$out"
}
'''


def _bash(
    script: str,
    extra_env: dict[str, str] | None = None,
    jq_stub: str | None = None,
    jq_out: str = "value",
    jq_fail: bool = False,
) -> subprocess.CompletedProcess[str]:
    if BASH is None:
        raise RuntimeError("bash is required")
    env = os.environ.copy()
    env["DARWIN_SH_LIB_DIR"] = _posix_path(lib_dir())
    env.setdefault("DARWIN_SH_LANG", "en")
    if jq_stub is not None:
        env["DARWIN_SH_TOOL_JQ"] = "jq_stub"
        env["JQ_STUB_LOG"] = jq_stub
        env["JQ_STUB_OUT"] = jq_out
        env["JQ_STUB_FAIL"] = "1" if jq_fail else "0"
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", JQ_STUB + script],
        capture_output=True,
        text=True,
        env=env,
        check=False,
    )


LOAD = 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use json || exit 91'


def test_all_public_functions_support_help() -> None:
    result = _bash(
        LOAD + '''
for fn in valid exists get get_raw set jq; do
  dsh::json::"$fn" --help >/dev/null || { echo "no help: $fn" >&2; exit 10; }
done
'''
    )
    assert result.returncode == 0, result.stderr


def test_load_has_no_jq_dependency(tmp_path: Path) -> None:
    # No stub, no jq on PATH: sourcing must still succeed and probing jq must
    # fail only at call time with the transient code.
    result = _bash(
        LOAD + '''
dsh::json::jq >/dev/null 2>&1
[[ $? -eq 3 ]] || exit 10
echo survived
''',
        extra_env={"DARWIN_SH_TOOL_JQ": "/nonexistent/jq"},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_exists_is_pure_bash(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    result = _bash(
        LOAD + f'''
dsh::json::exists "{_posix_path(target)}" 2>/dev/null
[[ $? -eq 1 ]] || exit 10
printf '{{}}' > "{_posix_path(target)}"
dsh::json::exists "{_posix_path(target)}" || exit 11
'''
    )
    assert result.returncode == 0, result.stderr


def test_valid_delegates_to_jq_empty(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    target.write_text("{}")
    log = tmp_path / "jq.log"
    result = _bash(
        LOAD + f'''
dsh::json::valid "{_posix_path(target)}" || exit 10
dsh::json::valid "{_posix_path(target)}.missing" >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 11
''',
        jq_stub=_posix_path(log),
    )
    assert result.returncode == 0, result.stderr
    assert log.read_text().strip().endswith(f"empty {_posix_path(target)}")


def test_valid_reports_jq_failure(tmp_path: Path) -> None:
    target = tmp_path / "bad.json"
    target.write_text("not json")
    result = _bash(
        LOAD + f'''
dsh::json::valid "{_posix_path(target)}" >/dev/null 2>&1
[[ $? -eq 1 ]] || exit 10
echo survived
''',
        jq_stub=_posix_path(tmp_path / "jq.log"),
        jq_fail=True,
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_get_uses_raw_filter_and_preserves_false(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    target.write_text('{"flag": false}')
    log = tmp_path / "jq.log"
    result = _bash(
        LOAD + f'''
got="$(dsh::json::get "{_posix_path(target)}" '.flag')" || exit 10
[[ "$got" == false ]] || {{ echo "got=$got" >&2; exit 11; }}
''',
        jq_stub=_posix_path(log),
        jq_out="false",
    )
    assert result.returncode == 0, result.stderr
    assert "-r .flag" in log.read_text()


def test_get_defaults_on_empty_and_literal_null(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    target.write_text("{}")
    result = _bash(
        LOAD + f'''
a="$(dsh::json::get "{_posix_path(target)}" '.missing' --default fallback)" || exit 10
[[ "$a" == fallback ]] || {{ echo "a=$a" >&2; exit 11; }}
b="$(dsh::json::get "{_posix_path(target)}" '.missing' --default F)" || exit 12
[[ "$b" == F ]] || exit 13
''',
        jq_stub=_posix_path(tmp_path / "jq.log"),
        jq_out="",
    )
    assert result.returncode == 0, result.stderr

    result_null = _bash(
        LOAD + f'''
c="$(dsh::json::get "{_posix_path(target)}" '.missing' --default fallback)" || exit 10
[[ "$c" == fallback ]] || {{ echo "c=$c" >&2; exit 11; }}
''',
        jq_stub=_posix_path(tmp_path / "jq2.log"),
        jq_out="null",
    )
    assert result_null.returncode == 0, result_null.stderr


def test_get_without_default_keeps_empty_output(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    target.write_text("{}")
    result = _bash(
        LOAD + f'''
got="$(dsh::json::get "{_posix_path(target)}" '.missing')" || exit 10
[[ -z "$got" ]] || {{ echo "got=$got" >&2; exit 11; }}
echo survived
''',
        jq_stub=_posix_path(tmp_path / "jq.log"),
        jq_out="",
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_get_raw_preserves_json_type(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    target.write_text('{"n": 1}')
    log = tmp_path / "jq.log"
    result = _bash(
        LOAD + f'''
    got="$(dsh::json::get_raw "{_posix_path(target)}" '.n')" || exit 10
[[ "$got" == 1 ]] || {{ echo "got=$got" >&2; exit 11; }}
''',
        jq_stub=_posix_path(log),
        jq_out="1",
    )
    assert result.returncode == 0, result.stderr
    assert "-r" not in log.read_text()


def test_set_passes_arg_pairs_and_writes_atomically(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    target.write_text('{"a": 1}')
    log = tmp_path / "jq.log"
    # jq stub emits the new document; json.sh must replace the file via
    # file::atomic_write and leave no temp file behind.
    payload = '{"a": 1, "cmd": "hello world"}'
    result = _bash(
        LOAD + f'''
dsh::json::set "{_posix_path(target)}" '. + {{cmd: $cmd}}' --arg 'cmd=hello world' || exit 10
[[ "$(cat "{_posix_path(target)}")" == '{payload}' ]] || {{ echo "bad content" >&2; exit 11; }}
leftovers="$(find "{_posix_path(tmp_path)}" -name '.*.tmp.*' | wc -l)"
[[ "${{leftovers// /}}" == 0 ]] || {{ echo "leftover tmp" >&2; exit 12; }}
''',
        jq_stub=_posix_path(log),
        jq_out=payload,
    )
    assert result.returncode == 0, result.stderr
    recorded = log.read_text().strip()
    assert "--arg cmd 'hello world'" in recorded or '--arg cmd hello world' in recorded


def test_set_accepts_argjson(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    target.write_text("{}")
    log = tmp_path / "jq.log"
    result = _bash(
        LOAD + f'''
dsh::json::set "{_posix_path(target)}" '.n = $n' --argjson 'n=7' || exit 10
''',
        jq_stub=_posix_path(log),
        jq_out='{"n": 7}',
    )
    assert result.returncode == 0, result.stderr
    assert "--argjson n 7" in log.read_text()


def test_set_does_not_write_when_jq_fails(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    original = '{"a": 1}'
    target.write_text(original)
    result = _bash(
        LOAD + f'''
dsh::json::set "{_posix_path(target)}" '.a = 2' >/dev/null 2>&1
[[ $? -eq 1 ]] || exit 10
[[ "$(cat "{_posix_path(target)}")" == '{original}' ]] || {{ echo "file changed" >&2; exit 11; }}
echo survived
''',
        jq_stub=_posix_path(tmp_path / "jq.log"),
        jq_fail=True,
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"


def test_set_rejects_malformed_arg_and_bad_name(tmp_path: Path) -> None:
    target = tmp_path / "x.json"
    target.write_text("{}")
    result = _bash(
        LOAD + f'''
dsh::json::set "{_posix_path(target)}" '.' --arg 'novalue' >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 10
dsh::json::set "{_posix_path(target)}" '.' --arg 'bad-name=x' >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 11
dsh::json::set "{_posix_path(target)}" '.' --default x >/dev/null 2>&1
[[ $? -eq 2 ]] || exit 12
echo survived
''',
        jq_stub=_posix_path(tmp_path / "jq.log"),
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "survived"
