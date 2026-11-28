"""darwin-sh: locate, verify and export darwin-shell modules."""

from __future__ import annotations

import argparse
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

from . import MODULES, __version__, lib_dir


def _cmd_version(_args: argparse.Namespace) -> int:
    """Print the installed version."""
    print(__version__)
    return 0


def _cmd_lib(args: argparse.Namespace) -> int:
    """Print the library directory, or the path of one named module."""
    root = lib_dir()
    if args.module is None:
        print(root)
        return 0
    if args.module not in MODULES:
        print(f"darwin-sh: unknown module: {args.module}", file=sys.stderr)
        return 2
    print(root / f"{args.module}.sh")
    return 0


def _cmd_init(_args: argparse.Namespace) -> int:
    """Print a sourceable snippet that bootstraps the library."""
    root = lib_dir()
    print(f"DARWIN_SH_LIB_DIR={shlex.quote(str(root))}; export DARWIN_SH_LIB_DIR")
    print(f"source {shlex.quote(str(root / 'bootstrap.sh'))}")
    return 0


def _cmd_install(args: argparse.Namespace) -> int:
    """Copy the shipped modules to a stable directory outside the Python env."""
    target = Path(args.dir).expanduser()
    target.mkdir(parents=True, exist_ok=True)
    source = lib_dir()
    for name in ("bootstrap.sh", *(f"{m}.sh" for m in MODULES)):
        path = source / name
        if path.is_file():
            shutil.copy2(path, target / name)

    locale_source = source / "locale"
    if locale_source.is_dir():
        locale_target = target / "locale"
        locale_target.mkdir(parents=True, exist_ok=True)
        for path in sorted(locale_source.glob("*.sh")):
            shutil.copy2(path, locale_target / path.name)

    print(f"DARWIN_SH_LIB_DIR={shlex.quote(str(target))}; export DARWIN_SH_LIB_DIR")
    print(f"source {shlex.quote(str(target / 'bootstrap.sh'))}")
    return 0


def _cmd_doctor(_args: argparse.Namespace) -> int:
    """Report bootstrap prerequisites; exit non-zero only when loading is impossible."""
    root = lib_dir()
    bash = shutil.which("bash")
    if bash is None:
        # uv/isolated environments on Windows can drop bash from PATH; probe directly.
        for candidate in ("/usr/bin/bash", "/bin/bash", "C:/Program Files/Git/usr/bin/bash.exe"):
            if Path(candidate).is_file():
                bash = candidate
                break
    if bash is None:
        print("FAIL: bash not found on PATH", file=sys.stderr)
        return 1
    result = subprocess.run(
        [bash, "-c", 'printf "%s" "${BASH_VERSINFO[0]}"'],
        capture_output=True,
        text=True,
        check=False,
    )
    major = result.stdout.strip().splitlines()[0].strip() if result.stdout.strip() else ""
    if not major.isdigit() or int(major) < 4:
        print("FAIL: bash >= 4.0 is required", file=sys.stderr)
        return 1
    print(f"OK: darwin-shell {__version__}")
    print(f"OK: bash {major}")
    print(f"OK: lib dir {root}")
    if not (root / "bootstrap.sh").is_file():
        print("FAIL: bootstrap.sh is missing", file=sys.stderr)
        return 1
    missing = [m for m in MODULES if not (root / f"{m}.sh").is_file()]
    if missing:
        print("WARN: modules not yet shipped: " + ", ".join(missing))
    if not (root / "locale" / "zh_CN.sh").is_file():
        print("WARN: zh_CN locale table is missing")
    for tool in ("shellcheck", "bats"):
        state = "ok" if shutil.which(tool) else "absent (optional)"
        print(f"INFO: {tool} {state}")
    return 0


def main(argv: list[str] | None = None) -> int:
    """Entry point for the ``darwin-sh`` console script."""
    parser = argparse.ArgumentParser(
        prog="darwin-sh",
        description="Locate, verify and export darwin-shell modules.",
    )
    parser.add_argument(
        "--version", action="version", version=f"%(prog)s {__version__}"
    )
    commands = parser.add_subparsers(dest="command", required=True)

    commands.add_parser("version", help="print the installed version").set_defaults(
        func=_cmd_version
    )

    lib_parser = commands.add_parser("lib", help="print a module path")
    lib_parser.add_argument("module", nargs="?", help="module name, e.g. sched")
    lib_parser.set_defaults(func=_cmd_lib)

    commands.add_parser("init", help="print a sourceable bootstrap snippet").set_defaults(
        func=_cmd_init
    )
    install_parser = commands.add_parser(
        "install", help="copy modules to a stable directory"
    )
    install_parser.add_argument("--dir", required=True, dest="dir")
    install_parser.set_defaults(func=_cmd_install)
    commands.add_parser("doctor", help="check bootstrap prerequisites").set_defaults(
        func=_cmd_doctor
    )

    args = parser.parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    sys.exit(main())
