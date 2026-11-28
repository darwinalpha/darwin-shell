"""Contract tests for core.sh.

Each case runs in a fresh bash under a temporary sandbox; no test touches the
real home or data directory.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

from darwin_shell import lib_dir

BASH = shutil.which("bash")


def _posix_path(path: Path) -> str:
    cygpath = shutil.which("cygpath")
    if cygpath:
        return subprocess.run(
            [cygpath, "-u", str(path)], capture_output=True, text=True, check=True
        ).stdout.strip()
    return path.as_posix()


def _bash(script: str, extra_env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    if BASH is None:
        raise RuntimeError("bash is required")
    env = os.environ.copy()
    env["DARWIN_SH_LIB_DIR"] = _posix_path(lib_dir())
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", script],
        capture_output=True,
        text=True,
        env=env,
        check=False,
    )


def _load() -> str:
    return 'source "$DARWIN_SH_LIB_DIR/core.sh" || exit 90'


def test_core_does_not_mutate_shell_options_or_traps() -> None:
    result = _bash(
        f"""
        before="$-"
        {_load()}
        [[ "$-" == "$before" ]] || exit 10
        [[ -z "$(trap -p)" ]] || exit 11
        """
    )
    assert result.returncode == 0, result.stderr


def test_core_is_idempotent() -> None:
    result = _bash(
        f"""
        {_load()}
        source "$DARWIN_SH_LIB_DIR/core.sh" || exit 10
        [[ "${{_dsh_private_core_sourced}}" == 1 ]] || exit 11
        """
    )
    assert result.returncode == 0, result.stderr


def test_fail_returns_code_without_exiting() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::core::fail 7 "disk full"
        rc=$?
        [[ "$rc" -eq 7 ]] || exit 10
        echo survived
        """
    )
    assert result.returncode == 0, result.stderr
    assert "survived" in result.stdout
    assert "disk full" in result.stderr


def test_fail_rejects_non_numeric_code() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::core::fail not-a-code 2>/dev/null
        [[ $? -eq 2 ]] || exit 10
        """
    )
    assert result.returncode == 0, result.stderr


def test_have_cmd_and_require_cmd() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::core::have_cmd bash || exit 10
        if dsh::core::have_cmd definitely_not_a_real_command_xyz; then exit 11; fi
        dsh::core::require_cmd bash printf || exit 12
        dsh::core::require_cmd definitely_not_a_real_command_xyz 2>/dev/null
        [[ $? -eq 2 ]] || exit 13
        """
    )
    assert result.returncode == 0, result.stderr


def test_tool_override_wins() -> None:
    result = _bash(
        f"""
        {_load()}
        got=$(dsh::core::tool python) || exit 10
        [[ "$got" == "printf" ]] || exit 11
        """,
        {"DARWIN_SH_TOOL_PYTHON": "printf"},
    )
    assert result.returncode == 0, result.stderr


def test_tool_fallback_warns_once() -> None:
    # Both calls must run in the parent shell: warn_once state lives in an
    # associative array and is lost across the subshell of $(...).
    result = _bash(
        f"""
        {_load()}
        dsh::core::tool python >/dev/null 2>/tmp/dsh_warn_test || exit 10
        dsh::core::tool python >/dev/null 2>>/tmp/dsh_warn_test || exit 12
        n=$(grep -c 'falling back' /tmp/dsh_warn_test || true)
        [[ "$n" -eq 1 ]] || exit 13
        rm -f /tmp/dsh_warn_test
        """,
        {"DARWIN_SH_TOOL_PYTHON": "definitely_not_a_real_command_xyz"},
    )
    assert result.returncode == 0, result.stderr


def test_tool_unknown_name_is_usage_error() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::core::tool not_a_tool 2>/dev/null
        [[ $? -eq 2 ]] || exit 10
        """
    )
    assert result.returncode == 0, result.stderr


def test_dry_run_probe() -> None:
    result = _bash(
        f"""
        {_load()}
        if dsh::core::dry_run; then exit 10; fi
        """
    )
    assert result.returncode == 0, result.stderr
    result = _bash(
        f"""
        {_load()}
        dsh::core::dry_run || exit 10
        """,
        {"DARWIN_SH_DRY_RUN": "1"},
    )
    assert result.returncode == 0, result.stderr


def test_public_functions_have_help() -> None:
    result = _bash(
        f"""
        {_load()}
        for fn in fail have_cmd require_cmd tool warn_once dry_run; do
          dsh::core::$fn --help >/dev/null || exit 10
        done
        """
    )
    assert result.returncode == 0, result.stderr


def test_no_strict_mode_or_eval_in_library_sources() -> None:
    for path in sorted(lib_dir().glob("*.sh")):
        code_lines = [
            line for line in path.read_text(encoding="utf-8").splitlines()
            if not line.lstrip().startswith("#")
        ]
        code = "\n".join(code_lines)
        assert "set -e" not in code, path.name
        assert "set -u" not in code, path.name
        assert "set -o pipefail" not in code, path.name
        assert "eval " not in code, path.name
