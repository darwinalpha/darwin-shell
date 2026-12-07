"""Package metadata and path resolution for darwin-shell.

Python is used only to locate, verify and export the shell modules. The
modules themselves have no Python runtime dependency.
"""

from pathlib import Path

__version__ = "0.2.0"

SHARE_DIR = Path(__file__).resolve().parent / "share"

MODULES = (
    "i18n",
    "core",
    "env",
    "terminal",
    "log",
    "cli",
    "file",
    "json",
    "datetime",
    "lock",
    "process",
    "sched",
    "checkpoint",
    "stats",
    "notify",
    "queue",
    "worker",
)


def lib_dir() -> Path:
    """Return the absolute directory that contains the shipped shell modules."""
    return SHARE_DIR
