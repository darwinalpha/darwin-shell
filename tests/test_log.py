"""Contract tests for log.sh.

Each case runs in a fresh bash with captured streams. File sinks use pytest's
tmp_path, so no test writes into the project tree.
"""

from __future__ import annotations

import os
import re
import shlex
import shutil
import subprocess
from pathlib import Path

from darwin_shell import lib_dir

BASH = shutil.which("bash")
LINE = re.compile(r"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2} \[([A-Z]+)\] ([^:]+): (.*)$", re.M)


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


def _load() -> str:
    return (
        'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90\n'
        'dsh::use log || exit 91'
    )


def test_public_help_and_guard_are_idempotent() -> None:
    result = _bash(
        f"""{_load()}
source "$DARWIN_SH_LIB_DIR/log.sh" || exit 92
[[ "${{_dsh_private_log_sourced}}" == "1" ]] || exit 93
for fn in configure level file debug info warn error; do
  dsh::log::$fn --help >/dev/null || exit 10
done
printf 'OK\\n'
"""
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "OK\n"


def test_sourcing_creates_no_files_or_directories(tmp_path: Path) -> None:
    target = tmp_path / "must-not-exist"
    result = _bash(
        f"""{_load()}
printf 'OK\\n'
""",
        {"DARWIN_SH_LOG_DIR": _posix_path(target)},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "OK\n"
    assert not target.exists()


def test_default_level_keeps_debug_hidden_and_stdout_clean() -> None:
    result = _bash(
        f"""{_load()}
dsh::log::debug HIDDEN_DEBUG
dsh::log::info VISIBLE_INFO
dsh::log::warn VISIBLE_WARN
dsh::log::error VISIBLE_ERROR
printf 'STDOUT_MARK\\n'
"""
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout == "STDOUT_MARK\n"
    assert "HIDDEN_DEBUG" not in result.stderr
    matched = LINE.findall(result.stderr)
    assert [level for level, _, _ in matched] == ["INFO", "WARNING", "ERROR"]
    assert all(name == "dsh" for _, name, _ in matched)
    assert [msg for _, _, msg in matched] == ["VISIBLE_INFO", "VISIBLE_WARN", "VISIBLE_ERROR"]


def test_configure_level_filters_lower_severities() -> None:
    result = _bash(
        f"""{_load()}
dsh::log::configure --level ERROR || exit 10
dsh::log::info HIDDEN_INFO
dsh::log::warn HIDDEN_WARN
dsh::log::error SHOWN_ERROR
"""
    )
    assert result.returncode == 0, result.stderr
    assert "HIDDEN" not in result.stderr
    assert "SHOWN_ERROR" in result.stderr


def test_level_aliases_and_invalid_level() -> None:
    result = _bash(
        f"""{_load()}
dsh::log::configure --level WARN || exit 10
[[ "$(dsh::log::level)" == "2" ]] || exit 11
dsh::log::configure --level 3 || exit 12
[[ "$(dsh::log::level)" == "3" ]] || exit 13
dsh::log::configure --level NOPE 2>/dev/null
[[ $? -eq 2 ]] || exit 14
dsh::log::info AFTER_INVALID 2>/dev/null
[[ $? -eq 2 ]] || exit 15
"""
    )
    assert result.returncode == 0, result.stderr


def test_env_defaults_are_applied_on_first_use() -> None:
    result = _bash(
        f"""{_load()}
dsh::log::info HIDDEN_INFO
dsh::log::error SHOWN_ERROR
""",
        {"DARWIN_SH_LOG_LEVEL": "ERROR", "DARWIN_SH_LOG_NAME": "envname"},
    )
    assert result.returncode == 0, result.stderr
    assert "HIDDEN_INFO" not in result.stderr
    matched = LINE.findall(result.stderr)
    assert matched == [("ERROR", "envname", "SHOWN_ERROR")]


def test_file_sink_is_lazy_and_uncolored(tmp_path: Path) -> None:
    logdir = shlex.quote(_posix_path(tmp_path))
    result = _bash(
        f"""{_load()}
dsh::log::configure --name demo --dir {logdir} || exit 10
p="$(dsh::log::file)" || exit 11
[[ -n "$p" ]] || exit 12
dsh::log::info TO_FILE
printf '%s' "$p"
"""
    )
    assert result.returncode == 0, result.stderr
    files = sorted(tmp_path.glob("demo_*.log"))
    assert len(files) == 1
    assert Path(result.stdout).name == files[0].name
    content = files[0].read_text(encoding="utf-8")
    assert LINE.findall(content) == [("INFO", "demo", "TO_FILE")]
    assert "\x1b" not in content
    assert "TO_FILE" in result.stderr


def test_explicit_file_and_stderr_only(tmp_path: Path) -> None:
    target = tmp_path / "explicit.log"
    logdir = shlex.quote(_posix_path(tmp_path))
    explicit = shlex.quote(_posix_path(target))
    result = _bash(
        f"""{_load()}
dsh::log::configure --dir {logdir} --file {explicit} || exit 10
[[ "$(dsh::log::file)" == {explicit} ]] || exit 11
dsh::log::info TO_EXPLICIT
dsh::log::configure --stderr-only || exit 12
[[ -z "$(dsh::log::file)" ]] || exit 13
dsh::log::info STDERR_ONLY
"""
    )
    assert result.returncode == 0, result.stderr
    assert target.is_file()
    assert "TO_EXPLICIT" in target.read_text(encoding="utf-8")
    assert "STDERR_ONLY" not in target.read_text(encoding="utf-8")
    assert list(tmp_path.glob("dsh_*.log")) == []


def test_unwritable_file_warns_once_and_keeps_stderr() -> None:
    result = _bash(
        f"""{_load()}
dsh::log::configure --dir /dev/null/nope || exit 10
dsh::log::info FIRST
dsh::log::info SECOND
"""
    )
    assert result.returncode == 0
    assert result.stderr.count("cannot write log file") == 1
    assert "FIRST" in result.stderr
    assert "SECOND" in result.stderr


def test_color_is_applied_to_level_only(tmp_path: Path) -> None:
    logdir = shlex.quote(_posix_path(tmp_path))
    result = _bash(
        f"""{_load()}
DARWIN_SH_COLOR=always
dsh::log::configure --dir {logdir} --name demo || exit 10
dsh::log::error RED_ERROR
""",
        {"DARWIN_SH_COLOR": "always"},
    )
    assert result.returncode == 0, result.stderr
    assert "\x1b[0;31mERROR\x1b[0m" in result.stderr
    assert "\x1b" in result.stderr.split("RED_ERROR")[0]
    files = sorted(tmp_path.glob("demo_*.log"))
    assert len(files) == 1
    assert "\x1b" not in files[0].read_text(encoding="utf-8")


def test_zh_help_is_translated() -> None:
    result = _bash(
        f"""{_load()}
dsh::log::configure --help
""",
        {"DARWIN_SH_LANG": "zh"},
    )
    assert result.returncode == 0, result.stderr
    assert "用法：dsh::log::configure" in result.stdout
