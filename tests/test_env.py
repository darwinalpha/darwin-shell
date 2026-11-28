"""Contract tests for env.sh.

Every case runs in a fresh bash with an isolated library directory.
"""

from __future__ import annotations

import os
import shlex
import shutil
import subprocess
from pathlib import Path

import pytest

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
    return 'source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 90; dsh::use env || exit 91'


def test_parse_rules_and_no_expansion(tmp_path: Path) -> None:
    pwn = tmp_path / "pwned"
    pwn_q = shlex.quote(_posix_path(pwn))
    env_file = tmp_path / "sample.env"
    env_file.write_text(
        "\n".join(
            [
                "# leading comment",
                "  # indented comment",
                "export DSH_TEST_ALPHA=one",
                'DSH_TEST_BETA = "two words"   # trailing comment',
                "DSH_TEST_GAMMA='three # words'",
                "DSH_TEST_DELTA=four#five   # trailing comment",
                "DSH_TEST_EMPTY=",
                "DSH_TEST_LITERAL='${HOME}'",
                f"DSH_TEST_CMD='$(touch {pwn_q})'",
                'DSH_TEST_SPACED="  keep  "',
                'DSH_TEST_QUOTED="a\\"b\\\\c"',
                "DSH_TEST_DUP=first",
                "DSH_TEST_DUP=second",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    quoted = shlex.quote(_posix_path(env_file))
    result = _bash(
        f"""
        {_load()}
        dsh::env::parse {quoted} || exit 10
        [[ -z "${{DSH_TEST_ALPHA+x}}" ]] || exit 11

        dsh::env::load {quoted} || exit 12
        [[ "$DSH_TEST_ALPHA" == "one" ]] || exit 13
        [[ "$DSH_TEST_BETA" == "two words" ]] || exit 14
        [[ "$DSH_TEST_GAMMA" == "three # words" ]] || exit 15
        [[ "$DSH_TEST_DELTA" == "four#five" ]] || exit 16
        [[ -n "${{DSH_TEST_EMPTY+x}}" ]] || exit 17
        [[ -z "$DSH_TEST_EMPTY" ]] || exit 18
        [[ "$DSH_TEST_LITERAL" == '${{HOME}}' ]] || exit 19
        [[ "$DSH_TEST_CMD" == '$(touch {pwn_q})' ]] || exit 20
        [[ ! -e {pwn_q} ]] || exit 21
        [[ "$DSH_TEST_SPACED" == "  keep  " ]] || exit 22
        [[ "$DSH_TEST_QUOTED" == 'a"b\\c' ]] || exit 23
        [[ "$DSH_TEST_DUP" == "first" ]] || exit 24
        """
    )
    assert result.returncode == 0, result.stderr
    assert not pwn.exists()


def test_load_does_not_override_by_default(tmp_path: Path) -> None:
    env_file = tmp_path / "override.env"
    env_file.write_text("DSH_TEST_MODE=from-file\n", encoding="utf-8")
    quoted = shlex.quote(_posix_path(env_file))
    result = _bash(
        f"""
        {_load()}
        DSH_TEST_MODE=from-env
        dsh::env::load {quoted} || exit 10
        [[ "$DSH_TEST_MODE" == "from-env" ]] || exit 11
        dsh::env::load {quoted} --override || exit 12
        [[ "$DSH_TEST_MODE" == "from-file" ]] || exit 13
        dsh::env::load {quoted} --unknown 2>/dev/null
        [[ $? -eq 2 ]] || exit 14
        """
    )
    assert result.returncode == 0, result.stderr


def test_get_has_and_require(tmp_path: Path) -> None:
    result = _bash(
        f"""
        {_load()}
        unset DSH_TEST_MISSING DSH_TEST_SECRET
        [[ "$(dsh::env::get DSH_TEST_MISSING fallback)" == "fallback" ]] || exit 10
        DSH_TEST_MISSING=
        dsh::env::has DSH_TEST_MISSING || exit 11
        dsh::env::require DSH_TEST_MISSING || exit 12
        DSH_TEST_SECRET=topsecret
        unset DSH_TEST_MISSING
        dsh::env::require DSH_TEST_SECRET DSH_TEST_MISSING
        [[ $? -eq 2 ]] || exit 13
        """
    )
    assert result.returncode == 0, result.stderr
    assert "missing DSH_TEST_MISSING" in result.stderr
    assert "topsecret" not in result.stderr


@pytest.mark.parametrize(
    ("content", "expected"),
    [
        ("DSH_TEST_A=one\nJUSTKEY\n", ":2: expected KEY=VALUE"),
        ("bad-key=x\n", "invalid key: bad-key"),
        ("BASH_ENV=x\n", "key is not allowed: BASH_ENV"),
        ("DSH_TEST_A='oops\n", "unterminated single-quoted value"),
        ('DSH_TEST_A="oops\n', "unterminated double-quoted value"),
        ("DSH_TEST_A='x' junk\n", "unexpected text after quoted value"),
    ],
)
def test_parse_errors_are_explicit(tmp_path: Path, content: str, expected: str) -> None:
    env_file = tmp_path / "bad.env"
    env_file.write_text(content, encoding="utf-8")
    quoted = shlex.quote(_posix_path(env_file))
    result = _bash(
        f"""
        {_load()}
        dsh::env::parse {quoted} >/dev/null
        [[ $? -eq 2 ]] || exit 10
        """
    )
    assert result.returncode == 0, result.stderr
    assert expected in result.stderr


def test_bom_and_crlf_are_handled(tmp_path: Path) -> None:
    env_file = tmp_path / "windows.env"
    env_file.write_bytes(b"\xef\xbb\xbfDSH_TEST_A=one\r\nDSH_TEST_B=two\r\n")
    quoted = shlex.quote(_posix_path(env_file))
    result = _bash(
        f"""
        {_load()}
        dsh::env::load {quoted} || exit 10
        [[ "$DSH_TEST_A" == "one" ]] || exit 11
        [[ "$DSH_TEST_B" == "two" ]] || exit 12
        """
    )
    assert result.returncode == 0, result.stderr


def test_dry_run_prints_keys_only(tmp_path: Path) -> None:
    env_file = tmp_path / "dry.env"
    env_file.write_text("DSH_TEST_ONLY_KEY=secret-value\n", encoding="utf-8")
    quoted = shlex.quote(_posix_path(env_file))
    result = _bash(
        f"""
        {_load()}
        out="$(dsh::env::load {quoted})" || exit 10
        [[ "$out" == "DSH_TEST_ONLY_KEY" ]] || exit 11
        [[ -z "${{DSH_TEST_ONLY_KEY+x}}" ]] || exit 12
        printf '%s\n' "$out"
        """,
        {"DARWIN_SH_DRY_RUN": "1"},
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "DSH_TEST_ONLY_KEY"


def test_public_functions_have_help() -> None:
    result = _bash(
        f"""
        {_load()}
        for fn in parse load get has require; do
          dsh::env::$fn --help >/dev/null || exit 10
        done
        """
    )
    assert result.returncode == 0, result.stderr


def test_env_source_uses_no_external_parser_or_eval() -> None:
    code_lines = [
        line
        for line in (lib_dir() / "env.sh").read_text(encoding="utf-8").splitlines()
        if not line.lstrip().startswith("#")
    ]
    code = "\n".join(code_lines)
    for forbidden in ("sed ", "awk ", "grep ", "xargs ", "eval ", "set -e", "set -u"):
        assert forbidden not in code
