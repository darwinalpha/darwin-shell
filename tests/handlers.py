"""Tiny handlers used by the worker tests (kept importable, no side effects)."""

from __future__ import annotations

import os
from pathlib import Path

CALLS: list[str] = []


def echo(payload: str) -> str:
    CALLS.append(payload)
    return f"echo:{payload}"


def boom(payload: str) -> str:
    raise RuntimeError(f"boom on {payload}")


def pid_text(payload: str) -> str:
    import os

    return f"{payload}|{os.getpid()}"


def note_exit() -> None:
    """on_exit hook used by the teardown test."""
    Path(os.environ["WORKER_EXIT_FILE"]).write_text("closed\n", encoding="utf-8")


def note_exit() -> None:
    """on_exit hook used by the teardown test."""
    Path(os.environ["WORKER_EXIT_FILE"]).write_text("closed\n", encoding="utf-8")


def fail_always(payload: str) -> str:
    """Mark a unit failure the way the fetcher worker does."""
    return f"FAIL\t{payload or 3}"


def fail_always(payload: str) -> str:
    """Mark a unit failure the way the fetcher worker does."""
    return f"FAIL\t{payload or 3}"
