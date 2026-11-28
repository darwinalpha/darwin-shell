"""Contract tests for i18n.sh and its locale table."""

from __future__ import annotations

import os
import shlex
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


def _bash(script: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    if BASH is None:
        raise RuntimeError("bash is required")
    merged = os.environ.copy()
    merged["DARWIN_SH_LIB_DIR"] = _posix_path(lib_dir())
    # Host locale must not decide the outcome of a translation test.
    merged.pop("LANG", None)
    merged.pop("LC_ALL", None)
    merged.pop("LC_MESSAGES", None)
    if env:
        merged.update(env)
    return subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", script],
        capture_output=True,
        text=True,
        env=merged,
        check=False,
    )


def _load() -> str:
    return 'source "$DARWIN_SH_LIB_DIR/i18n.sh" || exit 90'


def test_i18n_does_not_mutate_shell_options_or_traps() -> None:
    result = _bash(
        f"""
        before="$-"
        {_load()}
        [[ "$-" == "$before" ]] || exit 10
        [[ -z "$(trap -p)" ]] || exit 11
        """
    )
    assert result.returncode == 0, result.stderr


def test_i18n_is_idempotent() -> None:
    result = _bash(
        f"""
        {_load()}
        source "$DARWIN_SH_LIB_DIR/i18n.sh" || exit 10
        [[ "${{_dsh_private_i18n_sourced}}" == 1 ]] || exit 11
        """
    )
    assert result.returncode == 0, result.stderr


def test_default_language_is_english() -> None:
    result = _bash(
        f"""
        {_load()}
        [[ "$(dsh::i18n::lang)" == "en" ]] || exit 10
        """
    )
    assert result.returncode == 0, result.stderr


def test_auto_detects_zh_from_locale() -> None:
    result = _bash(
        f"""
        {_load()}
        [[ "$(dsh::i18n::lang)" == "zh" ]] || exit 10
        got="$(dsh::i18n::t 'env::require: missing %1$s' FOO)" || exit 11
        [[ "$got" == 'env::require：缺少 FOO' ]] || exit 12
        printf '%s\n' "$got"
        """,
        {"LANG": "zh_CN.UTF-8"},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "env::require：缺少 FOO"


def test_explicit_lang_overrides_auto() -> None:
    result = _bash(
        f"""
        {_load()}
        [[ "$(dsh::i18n::lang)" == "en" ]] || exit 10
        got="$(dsh::i18n::t 'env::require: missing %1$s' FOO)" || exit 11
        [[ "$got" == 'env::require: missing FOO' ]] || exit 12
        """,
        {"DARWIN_SH_LANG": "en", "LANG": "zh_CN.UTF-8"},
    )
    assert result.returncode == 0, result.stderr


def test_set_lang_switches_at_runtime() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::i18n::set_lang zh || exit 10
        [[ "$(dsh::i18n::lang)" == "zh" ]] || exit 11
        got="$(dsh::i18n::t 'tool: unknown logical name: %1$s' foo)" || exit 12
        [[ "$got" == 'tool：未知逻辑工具名：foo' ]] || exit 13
        dsh::i18n::set_lang en || exit 14
        got="$(dsh::i18n::t 'tool: unknown logical name: %1$s' foo)" || exit 15
        [[ "$got" == 'tool: unknown logical name: foo' ]] || exit 16
        """
    )
    assert result.returncode == 0, result.stderr


def test_set_lang_rejects_unknown_value() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::i18n::set_lang klingon 2>/dev/null
        [[ $? -eq 2 ]] || exit 10
        [[ "$(dsh::i18n::lang)" == "en" ]] || exit 11
        """
    )
    assert result.returncode == 0, result.stderr


def test_missing_translation_falls_back_to_msgid() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::i18n::set_lang zh || exit 10
        got="$(dsh::i18n::t 'totally untranslated message')" || exit 11
        [[ "$got" == 'totally untranslated message' ]] || exit 12
        """
    )
    assert result.returncode == 0, result.stderr

    missing_dir = _bash(
        """
        source "$DARWIN_SH_LIB_DIR/i18n.sh" || exit 90
        DARWIN_SH_LIB_DIR=/does/not/exist
        dsh::i18n::set_lang zh 2>/dev/null || exit 10
        got="$(dsh::i18n::t 'env::require: missing %1$s' FOO)" || exit 11
        [[ "$got" == 'env::require: missing FOO' ]] || exit 12
        """
    )
    assert missing_dir.returncode == 0, missing_dir.stderr


def test_positional_placeholders_preserve_order() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::i18n::set_lang zh || exit 10
        got="$(dsh::i18n::t '%1$s=%2$s is unavailable; falling back to [%3$s]' A b c)" || exit 11
        [[ "$got" == 'A=b 不可用；回退到 [c]' ]] || exit 12
        got="$(dsh::i18n::t '%2$s before %1$s' one two)" || exit 13
        [[ "$got" == 'two before one' ]] || exit 14
        """
    )
    assert result.returncode == 0, result.stderr


def test_literal_percent_is_preserved() -> None:
    result = _bash(
        f"""
        {_load()}
        got="$(dsh::i18n::t '100% done')" || exit 10
        [[ "$got" == '100% done' ]] || exit 11
        got="$(dsh::i18n::t -n 'no newline')" || exit 12
        [[ "$got" == 'no newline' ]] || exit 13
        """
    )
    assert result.returncode == 0, result.stderr


def test_t_requires_msgid() -> None:
    result = _bash(
        f"""
        {_load()}
        dsh::i18n::t 2>/dev/null
        [[ $? -eq 2 ]] || exit 10
        """
    )
    assert result.returncode == 0, result.stderr


def test_public_functions_have_help() -> None:
    result = _bash(
        f"""
        {_load()}
        for fn in t set_lang lang; do
          dsh::i18n::$fn --help >/dev/null || exit 10
        done
        """
    )
    assert result.returncode == 0, result.stderr


def test_core_and_env_messages_switch_language() -> None:
    result = _bash(
        f"""
        source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90
        dsh::use i18n core env || exit 91
        dsh::i18n::set_lang zh || exit 10
        dsh::core::fail 7 'disk full' 2>/tmp/dsh_i18n_err
        [[ $? -eq 7 ]] || exit 11
        grep -q 'dsh：错误：disk full' /tmp/dsh_i18n_err || exit 12
        dsh::env::require DSH_TEST_ABSENT 2>>/tmp/dsh_i18n_err
        [[ $? -eq 2 ]] || exit 13
        grep -q 'env::require：缺少 DSH_TEST_ABSENT' /tmp/dsh_i18n_err || exit 14
        out="$(dsh::env::require --help)" || exit 15
        [[ "$out" == 用法：* ]] || exit 16
        rm -f /tmp/dsh_i18n_err
        """
    )
    assert result.returncode == 0, result.stderr


def test_render_survives_caller_errexit() -> None:
    # A caller may use set -e; library helpers must not terminate it via a
    # post-increment expression whose arithmetic status is 1 on the first pass.
    result = _bash(
        f"""
        set -euo pipefail
        source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90
        dsh::use i18n core env || exit 91
        out="$(dsh::i18n::t 'dsh: warn: %1$s' hello)"
        [[ "$out" == 'dsh: warn: hello' ]] || exit 10
        env_file="$(mktemp /tmp/dsh-i18n-errexit.XXXXXX)"
        printf 'A=1\\nB=2\\n' > "$env_file"
        dsh::env::parse "$env_file"
        rm -f -- "$env_file"
        echo ok
        """
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "ok"


def test_locale_table_is_packaged() -> None:
    assert (lib_dir() / "locale" / "zh_CN.sh").is_file()
