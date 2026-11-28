"""Contract tests for terminal.sh.

Cases run in a fresh bash with captured streams, so TTY-dependent behavior is
deterministic: stderr/stdout are pipes unless DARWIN_SH_COLOR=always.
"""

from __future__ import annotations

import os
import shutil
import subprocess

from darwin_shell import lib_dir

BASH = shutil.which("bash")


def _posix_path(path) -> str:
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
    return (
        'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90\n'
        'dsh::use terminal || exit 91'
    )


def test_public_help_and_guard_are_idempotent() -> None:
    result = _bash(
        rf"""{_load()}
source "$DARWIN_SH_LIB_DIR/terminal.sh" || exit 92
[[ "${{_dsh_private_terminal_sourced}}" == "1" ]] || exit 93
for fn in enabled code line info warn error; do
  dsh::terminal::$fn --help >/dev/null || exit 10
done
printf 'OK\n'
"""
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "OK\n"


def test_enabled_policy_precedence() -> None:
    result = _bash(
        rf"""{_load()}
DARWIN_SH_COLOR=never
dsh::terminal::enabled && exit 10
DARWIN_SH_COLOR=always
NO_COLOR=1
dsh::terminal::enabled || exit 11
DARWIN_SH_COLOR=auto
NO_COLOR=1
dsh::terminal::enabled && exit 12
DARWIN_SH_COLOR=auto
NO_COLOR=
dsh::terminal::enabled && exit 13
printf 'OK\n'
"""
    )
    assert result.returncode == 0, result.stderr
    assert result.stderr == ""


def test_code_respects_policy_and_validates_name() -> None:
    result = _bash(
        rf"""{_load()}
DARWIN_SH_COLOR=always
got="$(dsh::terminal::code red)"
[[ "$got" == $'\033[0;31m' ]] || exit 10
DARWIN_SH_COLOR=never
got="$(dsh::terminal::code red)"
[[ -z "$got" ]] || exit 11
dsh::terminal::code 2>/dev/null
[[ $? -eq 2 ]] || exit 12
dsh::terminal::code purple 2>/dev/null
[[ $? -eq 2 ]] || exit 13
"""
    )
    assert result.returncode == 0, result.stderr


def test_line_writes_to_selected_stream_without_reinterpreting_data() -> None:
    result = _bash(
        rf"""{_load()}
DARWIN_SH_COLOR=always
dsh::terminal::line stdout red 'a\tb 100%'
dsh::terminal::line stderr none 'back\slash'
printf 'MARK\n'
"""
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "\x1b[0;31ma\\tb 100%\x1b[0m\nMARK\n"
    assert result.stderr == "back\\slash\n"


def test_wrappers_write_only_stderr_and_never_exit() -> None:
    result = _bash(
        rf"""{_load()}
DARWIN_SH_COLOR=always
dsh::terminal::info INFO
dsh::terminal::warn WARN
dsh::terminal::error ERROR
printf 'STDOUT_MARK\n'
"""
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "STDOUT_MARK\n"
    assert result.stderr == (
        "\x1b[0;32mINFO\x1b[0m\n"
        "\x1b[0;33mWARN\x1b[0m\n"
        "\x1b[0;31mERROR\x1b[0m\n"
    )


def test_invalid_arguments_return_usage_code() -> None:
    result = _bash(
        rf"""{_load()}
DARWIN_SH_COLOR=never
dsh::terminal::enabled tty 2>/dev/null
[[ $? -eq 2 ]] || exit 10
dsh::terminal::line stdout purple x 2>/dev/null
[[ $? -eq 2 ]] || exit 11
dsh::terminal::code red tty 2>/dev/null
[[ $? -eq 2 ]] || exit 12
"""
    )
    assert result.returncode == 0, result.stderr


def test_invalid_color_env_warns_once() -> None:
    result = _bash(
        rf"""{_load()}
DARWIN_SH_COLOR=bogus
dsh::terminal::enabled || true
dsh::terminal::enabled || true
"""
    )
    assert result.returncode == 0
    assert result.stderr.count("invalid DARWIN_SH_COLOR") == 1
    assert "using auto" in result.stderr


def test_zh_help_is_translated() -> None:
    result = _bash(
        rf"""{_load()}
dsh::terminal::enabled --help
""",
        {"DARWIN_SH_LANG": "zh"},
    )
    assert result.returncode == 0, result.stderr
    assert "用法：dsh::terminal::enabled" in result.stdout
