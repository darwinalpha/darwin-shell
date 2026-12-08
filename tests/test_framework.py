"""Contract tests for the darwin-shell framework.

Each test sources bootstrap in a fresh bash process with a temporary sandbox,
so it never touches the real home or data directory.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

from darwin_shell import MODULES, lib_dir

BASH = shutil.which("bash")


def _posix_path(path: Path) -> str:
    """Convert a native path to a form the available bash understands."""
    cygpath = shutil.which("cygpath")
    if cygpath:
        return subprocess.run(
            [cygpath, "-u", str(path)], capture_output=True, text=True, check=True
        ).stdout.strip()
    return path.as_posix()


def _bash(script: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    if BASH is None:
        raise RuntimeError("bash is required to run framework tests")
    merged = os.environ.copy()
    merged["DARWIN_SH_LIB_DIR"] = _posix_path(lib_dir())
    if env:
        merged.update(env)
    return subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", script],
        capture_output=True,
        text=True,
        env=merged,
        check=False,
    )


def test_bootstrap_does_not_mutate_shell_options_or_traps() -> None:
    result = _bash(
        """
        before="$-"
        source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 10
        after="$-"
        [[ "$before" == "$after" ]] || exit 11
        [[ -z "$(trap -p)" ]] || exit 12
        declare -F dsh::use >/dev/null || exit 13
        declare -F dsh::lib_dir >/dev/null || exit 14
        """
    )
    assert result.returncode == 0, result.stderr


def test_bootstrap_is_idempotent() -> None:
    result = _bash(
        """
        source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 10
        source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 11
        [[ "${_dsh_private_bootstrap_sourced}" == "1" ]] || exit 12
        """
    )
    assert result.returncode == 0, result.stderr


def test_use_rejects_unknown_module_without_loading() -> None:
    result = _bash(
        """
        source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 10
        dsh::use not_a_module 2>/dev/null
        rc=$?
        [[ "$rc" -eq 2 ]] || exit 11
        [[ -z "${_dsh_private_bootstrap_loaded[not_a_module]:-}" ]] || exit 12
        """
    )
    assert result.returncode == 0, result.stderr


def test_lib_dir_prints_resolved_path() -> None:
    result = _bash(
        """
        source "$DARWIN_SH_LIB_DIR/bootstrap.sh" || exit 10
        got="$(dsh::lib_dir)" || exit 11
        [[ "$got" == "$DARWIN_SH_LIB_DIR" ]] || exit 12
        """
    )
    assert result.returncode == 0, result.stderr


def test_bootstrap_works_from_its_own_location_without_env() -> None:
    if BASH is None:
        raise RuntimeError("bash is required")
    lib = _posix_path(lib_dir() / "bootstrap.sh")
    result = subprocess.run(
        [BASH, "--noprofile", "--norc", "-c", f'source "{lib}" && dsh::lib_dir'],
        capture_output=True,
        text=True,
        env={k: v for k, v in os.environ.items() if k != "DARWIN_SH_LIB_DIR"},
        check=False,
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == _posix_path(lib_dir())


def test_module_manifest_matches_shipped_files() -> None:
    """Modules not yet implemented must be reported as missing, and the
    manifest must never list a compat shim (removed by decision)."""
    missing = [m for m in MODULES if not (lib_dir() / f"{m}.sh").is_file()]
    assert "core" not in missing
    assert "compat" not in MODULES
    assert "bootstrap.sh" not in [f"{m}.sh" for m in missing]


def test_source_files_use_lf_line_endings() -> None:
    """Python text-mode writes on Windows silently convert LF to CRLF.

    CRLF can break bash parsing and creates noisy diffs against the other
    darwin-* libraries, so it is a contract, not a formatting preference.
    """
    root = Path(__file__).resolve().parents[1]
    skip_dirs = {".venv", "dist", ".pytest_cache", "__pycache__"}
    text_names = {".gitattributes", ".editorconfig"}
    text_suffixes = {".sh", ".py", ".md", ".toml"}
    offenders: list[str] = []

    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        if any(part in skip_dirs for part in path.parts):
            continue
        if path.suffix not in text_suffixes and path.name not in text_names:
            continue
        if b"\r\n" in path.read_bytes():
            offenders.append(path.relative_to(root).as_posix())

    assert not offenders, f"CRLF found in: {', '.join(offenders)}"


def test_release_version_is_synced() -> None:
    """pyproject, Python metadata and the shell bootstrap must agree.

    0.2.0 was prepared with `bootstrap.sh` still advertising 0.1.0, so
    `darwin-sh version` and `DARWIN_SH_VERSION` disagreed. Catch that before a
    release tag instead of after upload.
    """
    import re

    from darwin_shell import __version__

    root = Path(__file__).resolve().parents[1]
    pyproject = (root / "pyproject.toml").read_text(encoding="utf-8")
    match = re.search(r'^version\s*=\s*"([^"]+)"', pyproject, re.M)
    assert match is not None, "pyproject.toml has no project version"
    packaged = match.group(1)
    assert __version__ == packaged, f"__version__={__version__} != pyproject={packaged}"

    bootstrap = (lib_dir() / "bootstrap.sh").read_text(encoding="utf-8")
    match = re.search(
        r'^DARWIN_SH_VERSION="\$\{DARWIN_SH_VERSION:-([^"]+)\}"', bootstrap, re.M
    )
    assert match is not None, "bootstrap.sh has no DARWIN_SH_VERSION default"
    assert match.group(1) == packaged, (
        f"bootstrap={match.group(1)} != pyproject={packaged}"
    )
